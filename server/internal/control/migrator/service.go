package migrator

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/liyuliang/meshimage/server/internal/control/evaluator"
	"github.com/liyuliang/meshimage/server/internal/control/node"
	"github.com/liyuliang/meshimage/server/internal/control/scheduler"
	"github.com/liyuliang/meshimage/server/internal/driver"
	"github.com/liyuliang/meshimage/server/internal/driver/meshagent"
)

var (
	ErrObjectNotFound      = errors.New("object not found")
	ErrDecommissionBlocked = errors.New("node decommission blocked by evaluator")
)

const (
	ObjectFolderOriginals = "originals"
	ObjectFolderThumbs    = "thumbs"
)

// ObjectRecord tracks an object's metadata and current replica node IDs.
type ObjectRecord struct {
	Namespace          string                   `json:"Namespace,omitempty"`
	Hash               string                   `json:"Hash"`
	Folder             string                   `json:"Folder,omitempty"`
	SizeBytes          int64                    `json:"SizeBytes"`
	ContentType        string                   `json:"ContentType"`
	Replicas           int                      `json:"Replicas"`
	NodeIDs            map[string]bool          `json:"NodeIDs"`
	PlacementDecisions []scheduler.NodeDecision `json:"PlacementDecisions,omitempty"`
}

// ObjectStorageKey maps a (namespace, folder, hash) tuple to the physical storage key.
// Empty namespace keeps the historical global key (plain hash).
func ObjectStorageKey(namespace, folder, hash string) string {
	cleanHash := strings.TrimLeft(strings.TrimSpace(hash), "/")
	ns := strings.Trim(strings.TrimSpace(namespace), "/")
	if ns == "" {
		return cleanHash
	}
	if strings.TrimSpace(folder) == "" {
		folder = ObjectFolderOriginals
	}
	return ns + "/" + strings.Trim(strings.TrimSpace(folder), "/") + "/" + cleanHash
}

func normalizeObjectFolder(folder string) string {
	if strings.TrimSpace(folder) == "" {
		return ObjectFolderOriginals
	}
	return strings.Trim(strings.TrimSpace(folder), "/")
}

func objectRecordKey(namespace, hash string) string {
	return strings.TrimSpace(namespace) + "\x00" + strings.TrimSpace(hash)
}

func storageKeyForRecord(rec *ObjectRecord) string {
	if rec == nil {
		return ""
	}
	if strings.TrimSpace(rec.Namespace) == "" {
		return rec.Hash
	}
	return ObjectStorageKey(rec.Namespace, rec.Folder, rec.Hash)
}

func alternateFolder(folder string) string {
	if normalizeObjectFolder(folder) == ObjectFolderThumbs {
		return ObjectFolderOriginals
	}
	return ObjectFolderThumbs
}

// Service coordinates object placement, reads, decommission evaluation, and data migration.
type Service struct {
	nodes       *node.Manager
	schedCfg    scheduler.Config
	db          *sql.DB
	mu          sync.RWMutex
	objects     map[string]*ObjectRecord
	drivers     map[string]driver.StorageDriver
	driverMaker func(n node.Node) driver.StorageDriver
}

// NewService creates an in-memory coordinator service backed by a node.Manager.
func NewService(nodes *node.Manager, cfg scheduler.Config) *Service {
	svc, _ := NewServiceWithDB(nodes, cfg, nil)
	return svc
}

// NewServiceWithDB creates a coordinator service backed by PostgreSQL, loading existing objects and locations.
func NewServiceWithDB(nodes *node.Manager, cfg scheduler.Config, db *sql.DB) (*Service, error) {
	if cfg.DefaultMaxUsagePct <= 0 {
		cfg.DefaultMaxUsagePct = 85
	}
	s := &Service{
		nodes:    nodes,
		schedCfg: cfg,
		db:       db,
		objects:  make(map[string]*ObjectRecord),
		drivers:  make(map[string]driver.StorageDriver),
		driverMaker: func(n node.Node) driver.StorageDriver {
			return meshagent.New(n.Endpoint)
		},
	}
	if db == nil {
		return s, nil
	}

		rows, err := db.Query(`SELECT COALESCE(namespace,''), hash, COALESCE(folder,'originals'), size_bytes, mime_type, target_replicas, COALESCE(placement_decisions, '[]'::jsonb) FROM objects`)
		if err != nil {
			return nil, err
		}
		defer rows.Close()
		for rows.Next() {
			var rec ObjectRecord
			var decJSON []byte
			if err := rows.Scan(&rec.Namespace, &rec.Hash, &rec.Folder, &rec.SizeBytes, &rec.ContentType, &rec.Replicas, &decJSON); err != nil {
				return nil, err
			}
			rec.Folder = normalizeObjectFolder(rec.Folder)
			rec.NodeIDs = make(map[string]bool)
			_ = json.Unmarshal(decJSON, &rec.PlacementDecisions)
			s.objects[objectRecordKey(rec.Namespace, rec.Hash)] = &rec
		}
	if err := rows.Err(); err != nil {
		return nil, err
	}

		locRows, err := db.Query(`SELECT COALESCE(namespace,''), object_hash, node_id FROM object_locations WHERE state = 'HEALTHY'`)
		if err != nil {
			return nil, err
		}
		defer locRows.Close()
		for locRows.Next() {
			var ns, h, nid string
			if err := locRows.Scan(&ns, &h, &nid); err != nil {
				return nil, err
			}
			if rec, ok := s.objects[objectRecordKey(ns, h)]; ok {
				rec.NodeIDs[nid] = true
			}
		}
	return s, locRows.Err()
}

// RegisterDriver binds a pre-configured StorageDriver (e.g. AliyunOSS or AWSS3) to a nodeID.
func (s *Service) RegisterDriver(nodeID string, drv driver.StorageDriver) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.drivers[nodeID] = drv
}

func (s *Service) driverFor(n node.Node) driver.StorageDriver {
	s.mu.Lock()
	defer s.mu.Unlock()

	if d, ok := s.drivers[n.ID]; ok {
		return d
	}
	d := s.driverMaker(n)
	s.drivers[n.ID] = d
	return d
}

// PutObject hashes the stream, selects heterogeneous target nodes, and writes replicas (legacy global namespace).
func (s *Service) PutObject(ctx context.Context, r io.Reader, contentType string, preferredRegion string, replicas int) (*ObjectRecord, error) {
	return s.PutObjectInNamespace(ctx, "", ObjectFolderOriginals, r, contentType, preferredRegion, replicas)
}

// PutObjectInNamespace hashes the stream and writes replicas under namespace/folder/hash.
func (s *Service) PutObjectInNamespace(ctx context.Context, namespace, folder string, r io.Reader, contentType string, preferredRegion string, replicas int) (*ObjectRecord, error) {
	data, err := io.ReadAll(r)
	if err != nil {
		return nil, err
	}
	sum := sha256.Sum256(data)
	hash := hex.EncodeToString(sum[:])
	size := int64(len(data))
	namespace = strings.Trim(strings.TrimSpace(namespace), "/")
	folder = normalizeObjectFolder(folder)

	s.mu.RLock()
	existing, ok := s.objects[objectRecordKey(namespace, hash)]
	s.mu.RUnlock()
	if ok {
		return existing, nil
	}

	targets, decisions, err := scheduler.SelectTargetsWithReport(s.nodes.List(), s.schedCfg, scheduler.PlacementRequest{
		ObjectSizeBytes: size,
		PreferredRegion: preferredRegion,
		TargetReplicas:  replicas,
	})
	if err != nil {
		return nil, err
	}
	return s.putObjectToTargets(ctx, namespace, folder, data, hash, size, contentType, replicas, targets, decisions)
}

// PutObjectToNode writes an object strictly to a single pinned storage node (legacy global namespace).
func (s *Service) PutObjectToNode(ctx context.Context, r io.Reader, contentType string, nodeID string) (*ObjectRecord, error) {
	return s.PutObjectToNodeInNamespace(ctx, "", ObjectFolderOriginals, r, contentType, nodeID)
}

// PutObjectToNodeInNamespace writes an object strictly to one pinned storage node under namespace/folder/hash.
func (s *Service) PutObjectToNodeInNamespace(ctx context.Context, namespace, folder string, r io.Reader, contentType string, nodeID string) (*ObjectRecord, error) {
	data, err := io.ReadAll(r)
	if err != nil {
		return nil, err
	}
	sum := sha256.Sum256(data)
	hash := hex.EncodeToString(sum[:])
	size := int64(len(data))
	namespace = strings.Trim(strings.TrimSpace(namespace), "/")
	folder = normalizeObjectFolder(folder)

	s.mu.RLock()
	existing, ok := s.objects[objectRecordKey(namespace, hash)]
	s.mu.RUnlock()
	if ok && existing.NodeIDs[nodeID] {
		return existing, nil
	}

	t, err := s.nodes.Get(nodeID)
	if err != nil {
		return nil, fmt.Errorf("pinned storage %s not found: %w", nodeID, err)
	}
	maxPct := s.schedCfg.DefaultMaxUsagePct
	if maxPct <= 0 {
		maxPct = 85
	}
	if !t.CanAcceptWrite(size, maxPct, s.schedCfg.MinFreeBytes) {
		return nil, fmt.Errorf("pinned storage %s cannot accept write (status=%s, free=%d)", nodeID, t.Status, t.FreeBytes)
	}
	decisions := []scheduler.NodeDecision{{
		NodeID:       t.ID,
		Region:       t.Region,
		DiskType:     string(t.DiskType),
		FreeBytes:    t.FreeBytes,
		Eligible:     true,
		Score:        1,
		Selected:     true,
		SelectReason: "selected (pinned external storage)",
	}}
	return s.putObjectToTargets(ctx, namespace, folder, data, hash, size, contentType, 1, []node.Node{t}, decisions)
}

func (s *Service) putObjectToTargets(ctx context.Context, namespace, folder string, data []byte, hash string, size int64, contentType string, replicas int, targets []node.Node, decisions []scheduler.NodeDecision) (*ObjectRecord, error) {
	storageKey := ObjectStorageKey(namespace, folder, hash)
	placed := make(map[string]bool, len(targets))
	for _, t := range targets {
		drv := s.driverFor(t)
		if err := drv.Put(ctx, storageKey, bytes.NewReader(data), size, driver.ObjectMeta{
			Key:         storageKey,
			SizeBytes:   size,
			ContentType: contentType,
		}); err != nil {
			return nil, fmt.Errorf("write replica to node %s: %w", t.ID, err)
		}
		placed[t.ID] = true
		_, _ = s.nodes.Heartbeat(t.ID, node.HeartbeatPayload{
			UsedBytes: t.UsedBytes + size,
			FreeBytes: max64(0, t.FreeBytes-size),
		})
	}

	rec := &ObjectRecord{
		Namespace:          namespace,
		Hash:               hash,
		Folder:             folder,
		SizeBytes:          size,
		ContentType:        contentType,
		Replicas:           replicas,
		NodeIDs:            placed,
		PlacementDecisions: decisions,
	}
	s.mu.Lock()
	s.objects[objectRecordKey(namespace, hash)] = rec
	s.mu.Unlock()

	if s.db != nil {
		decJSON, _ := json.Marshal(decisions)
		tx, err := s.db.BeginTx(ctx, nil)
		if err == nil {
			_, _ = tx.ExecContext(ctx, `
				INSERT INTO objects (namespace, hash, folder, size_bytes, mime_type, target_replicas, placement_decisions)
				VALUES ($1,$2,$3,$4,$5,$6,$7)
				ON CONFLICT (namespace, hash) DO UPDATE SET folder = EXCLUDED.folder, placement_decisions = EXCLUDED.placement_decisions`,
				rec.Namespace, rec.Hash, rec.Folder, rec.SizeBytes, rec.ContentType, rec.Replicas, decJSON,
			)
			for nid := range placed {
				_, _ = tx.ExecContext(ctx, `
					INSERT INTO object_locations (namespace, object_hash, node_id, state, verified_at)
					VALUES ($1,$2,$3,'HEALTHY',NOW())
					ON CONFLICT (namespace, object_hash, node_id) DO UPDATE SET state = 'HEALTHY', verified_at = NOW()`,
					rec.Namespace, rec.Hash, nid,
				)
			}
			_ = tx.Commit()
		}
	}
	return rec, nil
}

// PresignPutForNode returns a presigned direct-upload URL for a storage node if supported by its driver.
func (s *Service) PresignPutForNode(ctx context.Context, nodeID, key, contentType string, ttl time.Duration) (string, error) {
	n, err := s.nodes.Get(nodeID)
	if err != nil {
		return "", err
	}
	drv := s.driverFor(n)
	return drv.PresignPut(ctx, key, contentType, ttl)
}

// PresignGetForObject returns a presigned direct-download URL for the first eligible node holding hash (legacy global namespace).
func (s *Service) PresignGetForObject(ctx context.Context, hash string, directNodes map[string]bool, ttl time.Duration) (string, string, error) {
	return s.PresignGetForObjectInNamespace(ctx, "", "", hash, directNodes, ttl)
}

// PresignGetForObjectInNamespace returns a presigned direct-download URL resolving namespace first, then legacy global objects.
func (s *Service) PresignGetForObjectInNamespace(ctx context.Context, namespace, folder, hash string, directNodes map[string]bool, ttl time.Duration) (string, string, error) {
	s.mu.RLock()
	rec, ok := s.resolveRecordLocked(namespace, hash)
	var nodeIDs []string
	var storageKey string
	if ok {
		for nid := range rec.NodeIDs {
			nodeIDs = append(nodeIDs, nid)
		}
		storageKey = storageKeyForRecord(rec)
	}
	s.mu.RUnlock()
	if !ok {
		return "", "", ErrObjectNotFound
	}
	keys := []string{storageKey}
	if rec.Namespace != "" {
		alt := ObjectStorageKey(rec.Namespace, alternateFolder(rec.Folder), rec.Hash)
		if alt != "" && alt != storageKey {
			keys = append(keys, alt)
		}
	}
	for _, nid := range nodeIDs {
		if !directNodes[nid] {
			continue
		}
		n, err := s.nodes.Get(nid)
		if err != nil || n.Status != node.StatusActive {
			continue
		}
		drv := s.driverFor(n)
		for _, key := range keys {
			if u, err := drv.PresignGet(ctx, key, ttl); err == nil && u != "" {
				return nid, u, nil
			}
		}
	}
	return "", "", driver.ErrUnsupported
}

func (s *Service) resolveRecordLocked(namespace, hash string) (*ObjectRecord, bool) {
	hash = strings.TrimSpace(hash)
	rec, ok := s.objects[objectRecordKey(namespace, hash)]
	if ok && rec != nil {
		return rec, true
	}
	if strings.TrimSpace(namespace) != "" {
		rec, ok = s.objects[objectRecordKey("", hash)]
		if ok && rec != nil {
			return rec, true
		}
	}
	return nil, false
}

// RegisterExternalObject records an object uploaded directly by a client to a storage node (legacy global namespace).
func (s *Service) RegisterExternalObject(ctx context.Context, hash string, size int64, contentType, nodeID string) (*ObjectRecord, error) {
	return s.RegisterExternalObjectInNamespace(ctx, "", ObjectFolderOriginals, hash, size, contentType, nodeID)
}

// RegisterExternalObjectInNamespace records a directly uploaded object under namespace/folder/hash.
func (s *Service) RegisterExternalObjectInNamespace(ctx context.Context, namespace, folder, hash string, size int64, contentType, nodeID string) (*ObjectRecord, error) {
	if hash == "" || nodeID == "" {
		return nil, errors.New("hash and nodeID are required")
	}
	namespace = strings.Trim(strings.TrimSpace(namespace), "/")
	folder = normalizeObjectFolder(folder)
	t, err := s.nodes.Get(nodeID)
	if err != nil {
		return nil, err
	}
	placed := map[string]bool{nodeID: true}
	decisions := []scheduler.NodeDecision{{
		NodeID:       t.ID,
		Region:       t.Region,
		DiskType:     string(t.DiskType),
		FreeBytes:    t.FreeBytes,
		Eligible:     true,
		Score:        1,
		Selected:     true,
		SelectReason: "selected (client direct upload)",
	}}
	if size > 0 {
		_, _ = s.nodes.Heartbeat(t.ID, node.HeartbeatPayload{
			UsedBytes: t.UsedBytes + size,
			FreeBytes: max64(0, t.FreeBytes-size),
		})
	}
	rec := &ObjectRecord{
		Namespace:          namespace,
		Hash:               hash,
		Folder:             folder,
		SizeBytes:          size,
		ContentType:        contentType,
		Replicas:           1,
		NodeIDs:            placed,
		PlacementDecisions: decisions,
	}
	s.mu.Lock()
	if existing, ok := s.objects[objectRecordKey(namespace, hash)]; ok {
		existing.NodeIDs[nodeID] = true
		rec = existing
	} else {
		s.objects[objectRecordKey(namespace, hash)] = rec
	}
	s.mu.Unlock()

	if s.db != nil {
		decJSON, _ := json.Marshal(rec.PlacementDecisions)
		tx, err := s.db.BeginTx(ctx, nil)
		if err == nil {
			_, _ = tx.ExecContext(ctx, `
				INSERT INTO objects (namespace, hash, folder, size_bytes, mime_type, target_replicas, placement_decisions)
				VALUES ($1,$2,$3,$4,$5,$6,$7)
				ON CONFLICT (namespace, hash) DO UPDATE SET folder = EXCLUDED.folder, placement_decisions = EXCLUDED.placement_decisions`,
				rec.Namespace, rec.Hash, rec.Folder, rec.SizeBytes, rec.ContentType, rec.Replicas, decJSON,
			)
			_, _ = tx.ExecContext(ctx, `
				INSERT INTO object_locations (namespace, object_hash, node_id, state, verified_at)
				VALUES ($1,$2,$3,'HEALTHY',NOW())
				ON CONFLICT (namespace, object_hash, node_id) DO UPDATE SET state = 'HEALTHY', verified_at = NOW()`,
				rec.Namespace, rec.Hash, nodeID,
			)
			_ = tx.Commit()
		}
	}
	return rec, nil
}

// ListObjects returns all stored object records sorted by hash.
func (s *Service) ListObjects() []*ObjectRecord {
	s.mu.RLock()
	defer s.mu.RUnlock()

	out := make([]*ObjectRecord, 0, len(s.objects))
	for _, rec := range s.objects {
		nodesCopy := make(map[string]bool, len(rec.NodeIDs))
		for k, v := range rec.NodeIDs {
			nodesCopy[k] = v
		}
		out = append(out, &ObjectRecord{
			Namespace:          rec.Namespace,
			Hash:               rec.Hash,
			Folder:             rec.Folder,
			SizeBytes:          rec.SizeBytes,
			ContentType:        rec.ContentType,
			Replicas:           rec.Replicas,
			NodeIDs:            nodesCopy,
			PlacementDecisions: rec.PlacementDecisions,
		})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Hash < out[j].Hash })
	return out
}

// GetObject reads an object from the healthiest/preferred-region replica with failover (legacy global namespace).
func (s *Service) GetObject(ctx context.Context, hash string, preferredRegion string) (io.ReadCloser, driver.ObjectMeta, error) {
	return s.GetObjectRange(ctx, hash, preferredRegion, nil)
}

// GetObjectMeta returns metadata for a stored object hash (legacy global namespace).
func (s *Service) GetObjectMeta(hash string) (ObjectRecord, bool) {
	return s.GetObjectMetaInNamespace("", hash)
}

// GetObjectMetaInNamespace returns metadata for namespace/hash, falling back to legacy global objects.
func (s *Service) GetObjectMetaInNamespace(namespace, hash string) (ObjectRecord, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	rec, ok := s.resolveRecordLocked(namespace, hash)
	if !ok || rec == nil {
		return ObjectRecord{}, false
	}
	return *rec, true
}

// GetObjectRange reads an optional byte range of an object from the healthiest/preferred-region replica (legacy global namespace).
func (s *Service) GetObjectRange(ctx context.Context, hash string, preferredRegion string, rangeOpt *driver.ByteRange) (io.ReadCloser, driver.ObjectMeta, error) {
	return s.GetObjectRangeInNamespace(ctx, "", "", hash, preferredRegion, rangeOpt)
}

// GetObjectRangeInNamespace reads a byte range resolving namespace first, then legacy global objects.
func (s *Service) GetObjectRangeInNamespace(ctx context.Context, namespace, folder, hash string, preferredRegion string, rangeOpt *driver.ByteRange) (io.ReadCloser, driver.ObjectMeta, error) {
	s.mu.RLock()
	rec, ok := s.resolveRecordLocked(namespace, hash)
	if !ok {
		s.mu.RUnlock()
		return nil, driver.ObjectMeta{}, ErrObjectNotFound
	}
	nodeIDs := make([]string, 0, len(rec.NodeIDs))
	for id := range rec.NodeIDs {
		nodeIDs = append(nodeIDs, id)
	}
	primaryKey := storageKeyForRecord(rec)
	altKey := ""
	if rec.Namespace != "" {
		altKey = ObjectStorageKey(rec.Namespace, alternateFolder(rec.Folder), rec.Hash)
	}
	s.mu.RUnlock()

	var ordered []node.Node
	for _, id := range nodeIDs {
		n, err := s.nodes.Get(id)
		if err != nil || n.Status == node.StatusOffline || n.Status == node.StatusDecommissioned {
			continue
		}
		if preferredRegion != "" && n.Region == preferredRegion {
			ordered = append([]node.Node{n}, ordered...)
		} else {
			ordered = append(ordered, n)
		}
	}

	keys := []string{primaryKey}
	if altKey != "" && altKey != primaryKey {
		keys = append(keys, altKey)
	}
	for _, n := range ordered {
		for _, key := range keys {
			rc, meta, err := s.driverFor(n).Get(ctx, key, rangeOpt)
			if err == nil {
				if meta.SizeBytes <= 0 && rec.SizeBytes > 0 {
					meta.SizeBytes = rec.SizeBytes
				}
				if meta.ContentType == "" {
					meta.ContentType = rec.ContentType
				}
				return rc, meta, nil
			}
		}
	}
	return nil, driver.ObjectMeta{}, ErrObjectNotFound
}

// EvaluateDecommission runs pre-decommission checks for nodeID.
func (s *Service) EvaluateDecommission(nodeID string) (evaluator.Report, error) {
	target, err := s.nodes.Get(nodeID)
	if err != nil {
		return evaluator.Report{}, err
	}

	peers := s.nodes.List()
	simNodes := make(map[string]node.Node, len(peers))
	for _, p := range peers {
		simNodes[p.ID] = p
	}

	s.mu.RLock()
	var targetBytes int64
	var orphanCount int64
	var unplaceableCount int64
	for _, rec := range s.objects {
		if !rec.NodeIDs[nodeID] {
			continue
		}
		targetBytes += rec.SizeBytes
		if len(rec.NodeIDs) == 1 && target.Status == node.StatusOffline {
			orphanCount++
		}

		// Simulate placement on non-replica peers to verify capacity & replica isolation.
		var candidates []node.Node
		for id, n := range simNodes {
			if id == nodeID || rec.NodeIDs[id] {
				continue
			}
			candidates = append(candidates, n)
		}
		chosen, selErr := scheduler.SelectTargets(candidates, s.schedCfg, scheduler.PlacementRequest{
			ObjectSizeBytes: rec.SizeBytes,
			TargetReplicas:  1,
		})
		if selErr != nil || len(chosen) == 0 {
			unplaceableCount++
			continue
		}
		dst := simNodes[chosen[0].ID]
		dst.UsedBytes += rec.SizeBytes
		dst.FreeBytes = max64(0, dst.FreeBytes-rec.SizeBytes)
		simNodes[dst.ID] = dst
	}
	s.mu.RUnlock()

	return evaluator.Evaluate(evaluator.Input{
		Target:                  target,
		Peers:                   peers,
		TargetObjectsBytes:      targetBytes,
		OrphanObjectsCount:      orphanCount,
		UnplaceableObjectsCount: unplaceableCount,
		DefaultMaxUsagePct:      s.schedCfg.DefaultMaxUsagePct,
	}), nil
}

// DecommissionNode evaluates first; if passed, drains and migrates all objects off nodeID before marking it DECOMMISSIONED.
func (s *Service) DecommissionNode(ctx context.Context, nodeID string) (evaluator.Report, error) {
	report, err := s.EvaluateDecommission(nodeID)
	if err != nil {
		return report, err
	}
	if !report.Passed {
		return report, ErrDecommissionBlocked
	}
	if report.SkipMigrate {
		_, _ = s.nodes.SetStatus(nodeID, node.StatusDecommissioned)
		return report, nil
	}

	if _, err := s.nodes.SetStatus(nodeID, node.StatusDraining); err != nil {
		return report, err
	}
	if _, err := s.nodes.SetStatus(nodeID, node.StatusMigrating); err != nil {
		return report, err
	}

	s.mu.RLock()
	var toMigrate []*ObjectRecord
	for _, rec := range s.objects {
		if rec.NodeIDs[nodeID] {
			toMigrate = append(toMigrate, rec)
		}
	}
	s.mu.RUnlock()

	srcNode, err := s.nodes.Get(nodeID)
	if err != nil {
		return report, err
	}

	for _, rec := range toMigrate {
		if err := s.migrateSingleObject(ctx, srcNode, rec); err != nil {
			return report, fmt.Errorf("migrate object %s: %w", rec.Hash, err)
		}
	}

	_, _ = s.nodes.SetStatus(nodeID, node.StatusDecommissioned)
	return report, nil
}

func (s *Service) migrateSingleObject(ctx context.Context, srcNode node.Node, rec *ObjectRecord) error {
	// Exclude nodes that already hold a replica (including srcNode, which is MIGRATING and won't be selected anyway).
	var candidates []node.Node
	for _, n := range s.nodes.List() {
		if n.ID == srcNode.ID || rec.NodeIDs[n.ID] {
			continue
		}
		candidates = append(candidates, n)
	}

	targets, err := scheduler.SelectTargets(candidates, s.schedCfg, scheduler.PlacementRequest{
		ObjectSizeBytes: rec.SizeBytes,
		TargetReplicas:  1,
	})
	if err != nil {
		return err
	}
	dstNode := targets[0]
	key := storageKeyForRecord(rec)

	rc, meta, err := s.driverFor(srcNode).Get(ctx, key, nil)
	if err != nil {
		return err
	}
	defer rc.Close()

	if err := s.driverFor(dstNode).Put(ctx, key, rc, rec.SizeBytes, driver.ObjectMeta{
		Key:         key,
		SizeBytes:   rec.SizeBytes,
		ContentType: meta.ContentType,
	}); err != nil {
		return err
	}

	if stat, err := s.driverFor(dstNode).Stat(ctx, key); err != nil || stat.SizeBytes != rec.SizeBytes {
		return fmt.Errorf("verify migrated object on %s failed: %w", dstNode.ID, err)
	}

	s.mu.Lock()
	rec.NodeIDs[dstNode.ID] = true
	delete(rec.NodeIDs, srcNode.ID)
	s.mu.Unlock()

	if s.db != nil {
		tx, txErr := s.db.BeginTx(ctx, nil)
		if txErr == nil {
			_, _ = tx.ExecContext(ctx, `
				INSERT INTO object_locations (namespace, object_hash, node_id, state, verified_at)
				VALUES ($1,$2,$3,'HEALTHY',NOW())
				ON CONFLICT (namespace, object_hash, node_id) DO UPDATE SET state = 'HEALTHY', verified_at = NOW()`,
				rec.Namespace, rec.Hash, dstNode.ID,
			)
			_, _ = tx.ExecContext(ctx, `DELETE FROM object_locations WHERE namespace = $1 AND object_hash = $2 AND node_id = $3`, rec.Namespace, rec.Hash, srcNode.ID)
			_ = tx.Commit()
		}
	}

	_ = s.driverFor(srcNode).Delete(ctx, key)
	return nil
}

// ReconcileResult reports how many under-replicated or over-replicated objects were reconciled.
type ReconcileResult struct {
	CheckedObjects  int `json:"checked_objects"`
	HealedReplicas  int `json:"healed_replicas"`
	TrimmedReplicas int `json:"trimmed_replicas"`
}

// ReconcileReplicas checks all objects and restores missing replicas when active healthy holders < target Replicas.
func (s *Service) ReconcileReplicas(ctx context.Context) (ReconcileResult, error) {
	s.mu.RLock()
	recs := make([]*ObjectRecord, 0, len(s.objects))
	for _, rec := range s.objects {
		recs = append(recs, rec)
	}
	s.mu.RUnlock()

	var res ReconcileResult
	for _, rec := range recs {
		res.CheckedObjects++
		if err := s.reconcileSingleObject(ctx, rec, &res); err != nil {
			return res, err
		}
	}
	return res, nil
}

func (s *Service) reconcileSingleObject(ctx context.Context, rec *ObjectRecord, res *ReconcileResult) error {
	for {
		s.mu.RLock()
		var healthySources []node.Node
		heldIDs := make(map[string]bool, len(rec.NodeIDs))
		for id := range rec.NodeIDs {
			heldIDs[id] = true
			n, err := s.nodes.Get(id)
			if err == nil && n.Status == node.StatusActive {
				healthySources = append(healthySources, n)
			}
		}
		s.mu.RUnlock()

		if len(healthySources) == 0 {
			return nil
		}

		// Trim excess active replicas (e.g. after an OFFLINE node recovers and rejoins).
		if len(healthySources) > rec.Replicas {
			sort.Slice(healthySources, func(i, j int) bool {
				return scheduler.ComputeWeight(healthySources[i], false) > scheduler.ComputeWeight(healthySources[j], false)
			})
			for _, trimNode := range healthySources[rec.Replicas:] {
				_ = s.driverFor(trimNode).Delete(ctx, storageKeyForRecord(rec))
					s.mu.Lock()
					delete(rec.NodeIDs, trimNode.ID)
					s.mu.Unlock()
					_, _ = s.nodes.Heartbeat(trimNode.ID, node.HeartbeatPayload{
						UsedBytes: max64(0, trimNode.UsedBytes-rec.SizeBytes),
						FreeBytes: trimNode.FreeBytes + rec.SizeBytes,
					})
					if s.db != nil {
						_, _ = s.db.ExecContext(ctx, `DELETE FROM object_locations WHERE namespace = $1 AND object_hash = $2 AND node_id = $3`, rec.Namespace, rec.Hash, trimNode.ID)
					}
				res.TrimmedReplicas++
			}
			return nil
		}

		if len(healthySources) == rec.Replicas {
			return nil
		}

		var candidates []node.Node
		for _, n := range s.nodes.List() {
			if heldIDs[n.ID] {
				continue
			}
			candidates = append(candidates, n)
		}

		targets, err := scheduler.SelectTargets(candidates, s.schedCfg, scheduler.PlacementRequest{
			ObjectSizeBytes: rec.SizeBytes,
			TargetReplicas:  1,
		})
		if err != nil || len(targets) == 0 {
			return nil // No eligible capacity yet; will retry on next reconcile cycle
		}
		dstNode := targets[0]

		var copied bool
		key := storageKeyForRecord(rec)
		for _, srcNode := range healthySources {
			rc, meta, err := s.driverFor(srcNode).Get(ctx, key, nil)
			if err != nil {
				continue
			}
			putErr := s.driverFor(dstNode).Put(ctx, key, rc, rec.SizeBytes, driver.ObjectMeta{
				Key:         key,
				SizeBytes:   rec.SizeBytes,
				ContentType: meta.ContentType,
			})
			_ = rc.Close()
			if putErr != nil {
				continue
			}
			if stat, err := s.driverFor(dstNode).Stat(ctx, key); err != nil || stat.SizeBytes != rec.SizeBytes {
				continue
			}
			copied = true
			break
		}
		if !copied {
			return nil
		}

		s.mu.Lock()
		rec.NodeIDs[dstNode.ID] = true
		s.mu.Unlock()

		_, _ = s.nodes.Heartbeat(dstNode.ID, node.HeartbeatPayload{
			UsedBytes: dstNode.UsedBytes + rec.SizeBytes,
			FreeBytes: max64(0, dstNode.FreeBytes-rec.SizeBytes),
		})

		if s.db != nil {
			_, _ = s.db.ExecContext(ctx, `
				INSERT INTO object_locations (namespace, object_hash, node_id, state, verified_at)
				VALUES ($1,$2,$3,'HEALTHY',NOW())
				ON CONFLICT (namespace, object_hash, node_id) DO UPDATE SET state = 'HEALTHY', verified_at = NOW()`,
				rec.Namespace, rec.Hash, dstNode.ID,
			)
		}
		res.HealedReplicas++
	}
}

func max64(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}
