package node

import (
	"database/sql"
	"errors"
	"sort"
	"sync"
	"time"
)

var (
	ErrNotFound          = errors.New("node not found")
	ErrCannotRemoveNode  = errors.New("node must be DECOMMISSIONED or CACHE_ONLY before removal")
	ErrInvalidTransition = errors.New("invalid node status transition")
)

// HeartbeatPayload carries dynamic metrics reported by a Storage Agent.
type HeartbeatPayload struct {
	UsedBytes      int64   `json:"used_bytes"`
	CacheUsedBytes int64   `json:"cache_used_bytes"`
	FreeBytes      int64   `json:"free_bytes"`
	CurrentBWMbps  int     `json:"current_bw_mbps"`
	IOWaitPct      float64 `json:"io_wait_pct"`
}

// Manager maintains live cluster node state in memory and optionally persists to PostgreSQL.
type Manager struct {
	mu    sync.RWMutex
	nodes map[string]Node
	db    *sql.DB
}

// NewManager creates an empty in-memory node manager.
func NewManager() *Manager {
	return &Manager{
		nodes: make(map[string]Node),
	}
}

// NewManagerWithDB creates a node manager backed by PostgreSQL, loading existing nodes on startup.
func NewManagerWithDB(db *sql.DB) (*Manager, error) {
	m := &Manager{
		nodes: make(map[string]Node),
		db:    db,
	}
	if db == nil {
		return m, nil
	}
	rows, err := db.Query(`
		SELECT id, name, role_mode, driver_type, region, COALESCE(zone,''), endpoint, status,
		       disk_type, total_bytes, cache_quota_bytes, COALESCE(max_usage_pct,0), max_bw_mbps,
		       used_bytes, cache_used_bytes, free_bytes, current_bw_mbps, io_wait_pct, weight_score,
		       COALESCE(last_heartbeat, NOW())
		FROM nodes`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	for rows.Next() {
		var n Node
		if err := rows.Scan(
			&n.ID, &n.Name, &n.RoleMode, &n.DriverType, &n.Region, &n.Zone, &n.Endpoint, &n.Status,
			&n.DiskType, &n.TotalBytes, &n.CacheQuotaBytes, &n.MaxUsagePct, &n.MaxBWMbps,
			&n.UsedBytes, &n.CacheUsedBytes, &n.FreeBytes, &n.CurrentBWMbps, &n.IOWaitPct, &n.WeightScore,
			&n.LastHeartbeat,
		); err != nil {
			return nil, err
		}
		m.nodes[n.ID] = n
	}
	return m, rows.Err()
}

func (m *Manager) persistNode(n Node) {
	if m.db == nil {
		return
	}
	var maxUsage any
	if n.MaxUsagePct > 0 {
		maxUsage = n.MaxUsagePct
	}
	_, _ = m.db.Exec(`
		INSERT INTO nodes (
			id, name, role_mode, driver_type, region, zone, endpoint, status,
			disk_type, total_bytes, cache_quota_bytes, max_usage_pct, max_bw_mbps,
			used_bytes, cache_used_bytes, free_bytes, current_bw_mbps, io_wait_pct, weight_score, last_heartbeat
		) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20)
		ON CONFLICT (id) DO UPDATE SET
			name = EXCLUDED.name,
			role_mode = EXCLUDED.role_mode,
			driver_type = EXCLUDED.driver_type,
			region = EXCLUDED.region,
			zone = EXCLUDED.zone,
			endpoint = EXCLUDED.endpoint,
			status = EXCLUDED.status,
			disk_type = EXCLUDED.disk_type,
			total_bytes = EXCLUDED.total_bytes,
			cache_quota_bytes = EXCLUDED.cache_quota_bytes,
			max_usage_pct = EXCLUDED.max_usage_pct,
			max_bw_mbps = EXCLUDED.max_bw_mbps,
			used_bytes = EXCLUDED.used_bytes,
			cache_used_bytes = EXCLUDED.cache_used_bytes,
			free_bytes = EXCLUDED.free_bytes,
			current_bw_mbps = EXCLUDED.current_bw_mbps,
			io_wait_pct = EXCLUDED.io_wait_pct,
			weight_score = EXCLUDED.weight_score,
			last_heartbeat = EXCLUDED.last_heartbeat`,
		n.ID, n.Name, string(n.RoleMode), n.DriverType, n.Region, n.Zone, n.Endpoint, string(n.Status),
		string(n.DiskType), n.TotalBytes, n.CacheQuotaBytes, maxUsage, n.MaxBWMbps,
		n.UsedBytes, n.CacheUsedBytes, n.FreeBytes, n.CurrentBWMbps, n.IOWaitPct, n.WeightScore, n.LastHeartbeat,
	)
}

// Register adds or updates a node and transitions JOINING nodes to ACTIVE.
func (m *Manager) Register(n Node) Node {
	m.mu.Lock()
	defer m.mu.Unlock()

	if n.RoleMode == "" {
		n.RoleMode = RoleHybrid
	}
	if n.Status == "" || n.Status == StatusJoining {
		n.Status = StatusActive
	}
	n.LastHeartbeat = time.Now().UTC()
	m.nodes[n.ID] = n
	m.persistNode(n)
	return n
}

// Heartbeat updates dynamic capacity and load metrics for an active/draining node.
func (m *Manager) Heartbeat(id string, hb HeartbeatPayload) (Node, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	n, ok := m.nodes[id]
	if !ok {
		return Node{}, ErrNotFound
	}
	n.UsedBytes = hb.UsedBytes
	n.CacheUsedBytes = hb.CacheUsedBytes
	n.FreeBytes = hb.FreeBytes
	n.CurrentBWMbps = hb.CurrentBWMbps
	n.IOWaitPct = hb.IOWaitPct
	n.LastHeartbeat = time.Now().UTC()
	if n.Status == StatusOffline {
		n.Status = StatusActive
	}
	m.nodes[id] = n
	m.persistNode(n)
	return n, nil
}

// Get returns a single node by ID.
func (m *Manager) Get(id string) (Node, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()

	n, ok := m.nodes[id]
	if !ok {
		return Node{}, ErrNotFound
	}
	return n, nil
}

// List returns all registered nodes sorted by ID.
func (m *Manager) List() []Node {
	m.mu.RLock()
	defer m.mu.RUnlock()

	out := make([]Node, 0, len(m.nodes))
	for _, n := range m.nodes {
		out = append(out, n)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out
}

// SetStatus updates a node's lifecycle status.
func (m *Manager) SetStatus(id string, status Status) (Node, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	n, ok := m.nodes[id]
	if !ok {
		return Node{}, ErrNotFound
	}
	n.Status = status
	m.nodes[id] = n
	m.persistNode(n)
	return n, nil
}

// Remove deletes a node only if it is CACHE_ONLY or has completed decommission (DECOMMISSIONED).
func (m *Manager) Remove(id string) error {
	m.mu.Lock()
	defer m.mu.Unlock()

	n, ok := m.nodes[id]
	if !ok {
		return ErrNotFound
	}
	if n.RoleMode != RoleCacheOnly && n.Status != StatusDecommissioned {
		return ErrCannotRemoveNode
	}
	delete(m.nodes, id)
	if m.db != nil {
		_, _ = m.db.Exec(`DELETE FROM nodes WHERE id = $1`, id)
	}
	return nil
}

// MarkStaleOffline transitions ACTIVE nodes with expired heartbeats to OFFLINE.
func (m *Manager) MarkStaleOffline(timeout time.Duration) []string {
	m.mu.Lock()
	defer m.mu.Unlock()

	cutoff := time.Now().UTC().Add(-timeout)
	var marked []string
	for id, n := range m.nodes {
		if n.DiskType == DiskCloudObject {
			continue
		}
		if n.Status == StatusActive && n.LastHeartbeat.Before(cutoff) {
			n.Status = StatusOffline
			m.nodes[id] = n
			marked = append(marked, id)
		}
	}
	return marked
}
