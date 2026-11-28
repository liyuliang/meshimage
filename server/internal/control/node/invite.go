package node

import (
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"errors"
	"sync"
	"time"
)

var (
	ErrInviteNotFound  = errors.New("invite token not found")
	ErrInviteExpired   = errors.New("invite token expired")
	ErrInviteExhausted = errors.New("invite token max uses reached")
)

// Invite represents a controlled join token issued by the control plane.
type Invite struct {
	Token     string    `json:"token"`
	InviteURL string    `json:"invite_url"`
	Region    string    `json:"region,omitempty"`
	Zone      string    `json:"zone,omitempty"`
	RoleMode  RoleMode  `json:"role_mode,omitempty"`
	MaxUses   int       `json:"max_uses"`
	UsedCount int       `json:"used_count"`
	ExpiresAt time.Time `json:"expires_at"`
	CreatedAt time.Time `json:"created_at"`
}

// CreateInviteRequest configures a new node join invite.
type CreateInviteRequest struct {
	Region           string   `json:"region"`
	Zone             string   `json:"zone"`
	RoleMode         RoleMode `json:"role_mode"`
	ExpiresInMinutes int      `json:"expires_in_minutes"`
	MaxUses          int      `json:"max_uses"`
}

// InviteManager issues and validates node join invites.
type InviteManager struct {
	mu      sync.Mutex
	invites map[string]*Invite
	db      *sql.DB
}

// NewInviteManager creates an in-memory invite manager.
func NewInviteManager() *InviteManager {
	return &InviteManager{
		invites: make(map[string]*Invite),
	}
}

// NewInviteManagerWithDB creates an invite manager backed by PostgreSQL.
func NewInviteManagerWithDB(db *sql.DB) (*InviteManager, error) {
	im := &InviteManager{
		invites: make(map[string]*Invite),
		db:      db,
	}
	if db == nil {
		return im, nil
	}
	rows, err := db.Query(`SELECT token, region, zone, role_mode, max_uses, used_count, expires_at, created_at FROM node_invites`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var inv Invite
		var role string
		if err := rows.Scan(&inv.Token, &inv.Region, &inv.Zone, &role, &inv.MaxUses, &inv.UsedCount, &inv.ExpiresAt, &inv.CreatedAt); err != nil {
			return nil, err
		}
		inv.RoleMode = RoleMode(role)
		im.invites[inv.Token] = &inv
	}
	return im, rows.Err()
}

// Create issues a new invite token and builds its full invite URL.
func (m *InviteManager) Create(baseURL string, req CreateInviteRequest) (Invite, error) {
	buf := make([]byte, 16)
	if _, err := rand.Read(buf); err != nil {
		return Invite{}, err
	}
	token := hex.EncodeToString(buf)

	if req.ExpiresInMinutes <= 0 {
		req.ExpiresInMinutes = 60
	}
	if req.MaxUses <= 0 {
		req.MaxUses = 1
	}

	now := time.Now().UTC()
	inv := &Invite{
		Token:     token,
		InviteURL: baseURL + "/api/v1/nodes/join?token=" + token,
		Region:    req.Region,
		Zone:      req.Zone,
		RoleMode:  req.RoleMode,
		MaxUses:   req.MaxUses,
		ExpiresAt: now.Add(time.Duration(req.ExpiresInMinutes) * time.Minute),
		CreatedAt: now,
	}

	m.mu.Lock()
	m.invites[token] = inv
	if m.db != nil {
		_, _ = m.db.Exec(`
			INSERT INTO node_invites (token, region, zone, role_mode, max_uses, used_count, expires_at, created_at)
			VALUES ($1,$2,$3,$4,$5,$6,$7,$8)`,
			inv.Token, inv.Region, inv.Zone, string(inv.RoleMode), inv.MaxUses, inv.UsedCount, inv.ExpiresAt, inv.CreatedAt,
		)
	}
	m.mu.Unlock()
	return *inv, nil
}

// Consume validates and consumes one use of the invite token.
func (m *InviteManager) Consume(token string) (Invite, error) {
	m.mu.Lock()
	defer m.mu.Unlock()

	inv, ok := m.invites[token]
	if !ok {
		return Invite{}, ErrInviteNotFound
	}
	if time.Now().UTC().After(inv.ExpiresAt) {
		return Invite{}, ErrInviteExpired
	}
	if inv.UsedCount >= inv.MaxUses {
		return Invite{}, ErrInviteExhausted
	}
	inv.UsedCount++
	if m.db != nil {
		_, _ = m.db.Exec(`UPDATE node_invites SET used_count = $1 WHERE token = $2`, inv.UsedCount, token)
	}
	return *inv, nil
}
