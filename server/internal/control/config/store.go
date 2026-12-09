package config

import (
	"database/sql"
	"encoding/json"
	"errors"
	"strconv"
	"sync"
	"time"
)

var (
	ErrNotFound = errors.New("config or credential not found")
)

// Credential stores encrypted S3/OSS access credentials.
type Credential struct {
	ID            int64     `json:"id"`
	Name          string    `json:"name"`
	Provider      string    `json:"provider"`
	Endpoint      string    `json:"endpoint"`
	Region        string    `json:"region"`
	Bucket        string    `json:"bucket"`
	AccessKeyID   string    `json:"access_key_id"`
	SecretEnc     string    `json:"-"` // Never serialize encrypted secret in JSON
	KeyVersion    int       `json:"key_version"`
	IsActive      bool      `json:"is_active"`
	CreatedAt     time.Time `json:"created_at"`
}

// Manager manages system_configs and encrypted storage_credentials.
type Manager struct {
	mu        sync.RWMutex
	masterKey string
	configs   map[string]string
	creds     map[int64]*Credential
	nextCred  int64
	db        *sql.DB
}

// NewManager creates a config/credential manager (with optional PostgreSQL backing).
func NewManager(masterKey string, db *sql.DB) *Manager {
	if masterKey == "" {
		masterKey = "meshimage-dev-master-key"
	}
	m := &Manager{
		masterKey: masterKey,
		configs: map[string]string{
			"node.max_disk_usage_pct":              "85",
			"node.min_free_bytes":                  "67108864",
			"decommission.capacity_buffer_ratio":   "1.10",
			"decommission.default_rate_limit_mbps": "50",
			"storage.chunk_threshold_bytes":        "67108864",
			"storage.default_replicas":             "2",
		},
		creds:    make(map[int64]*Credential),
		nextCred: 1,
		db:       db,
	}
	if db != nil {
		m.loadFromDB()
	}
	return m
}

func (m *Manager) loadFromDB() {
	if m.db == nil {
		return
	}
	if rows, err := m.db.Query(`SELECT config_key, config_value FROM system_configs`); err == nil {
		defer rows.Close()
		for rows.Next() {
			var k, v string
			if err := rows.Scan(&k, &v); err == nil && k != "" {
				m.configs[k] = v
			}
		}
	}
	if cRows, err := m.db.Query(`
		SELECT id, name, provider, COALESCE(endpoint,''), COALESCE(region,''), COALESCE(bucket,''),
		       COALESCE(access_key_id,''), COALESCE(secret_access_key_enc,''), COALESCE(key_version,1),
		       COALESCE(is_active,true), created_at
		FROM storage_credentials
		WHERE is_active = true
		ORDER BY id ASC`); err == nil {
		defer cRows.Close()
		var maxID int64
		for cRows.Next() {
			var c Credential
			if err := cRows.Scan(
				&c.ID, &c.Name, &c.Provider, &c.Endpoint, &c.Region, &c.Bucket,
				&c.AccessKeyID, &c.SecretEnc, &c.KeyVersion, &c.IsActive, &c.CreatedAt,
			); err == nil {
				m.creds[c.ID] = &c
				if c.ID > maxID {
					maxID = c.ID
				}
			}
		}
		if maxID >= m.nextCred {
			m.nextCred = maxID + 1
		}
	}
}

// SetConfig updates a system configuration key.
func (m *Manager) SetConfig(key, value, valueType, desc string) {
	m.mu.Lock()
	m.configs[key] = value
	m.mu.Unlock()

	if m.db != nil {
		_, _ = m.db.Exec(`
			INSERT INTO system_configs (config_key, config_value, value_type, description, updated_at)
			VALUES ($1,$2,$3,$4,NOW())
			ON CONFLICT (config_key) DO UPDATE SET config_value = EXCLUDED.config_value, updated_at = NOW()`,
			key, value, valueType, desc,
		)
	}
}

// GetInt returns an integer config value or fallback if missing/invalid.
func (m *Manager) GetInt(key string, fallback int) int {
	m.mu.RLock()
	raw, ok := m.configs[key]
	m.mu.RUnlock()
	if !ok {
		return fallback
	}
	v, err := strconv.Atoi(raw)
	if err != nil {
		return fallback
	}
	return v
}

// GetString returns a string config value or empty string if missing.
func (m *Manager) GetString(key string) string {
	m.mu.RLock()
	defer m.mu.RUnlock()
	return m.configs[key]
}

// SaveCredential encrypts secretPlain with AES-256-GCM and stores the credential.
func (m *Manager) SaveCredential(name, provider, endpoint, region, bucket, accessKeyID, secretPlain string) (*Credential, error) {
	enc, err := EncryptSecret(m.masterKey, secretPlain)
	if err != nil {
		return nil, err
	}
	now := time.Now().UTC()
	m.mu.Lock()
	var id int64
	var existingID int64
	for k, existing := range m.creds {
		if existing.Name == name {
			existingID = k
			break
		}
	}
	if existingID > 0 {
		id = existingID
	} else {
		id = m.nextCred
		m.nextCred++
	}
	c := &Credential{
		ID:          id,
		Name:        name,
		Provider:    provider,
		Endpoint:    endpoint,
		Region:      region,
		Bucket:      bucket,
		AccessKeyID: accessKeyID,
		SecretEnc:   enc,
		KeyVersion:  1,
		IsActive:    true,
		CreatedAt:   now,
	}
	if m.db != nil {
		var dbID int64
		if err := m.db.QueryRow(`
			INSERT INTO storage_credentials (name, provider, endpoint, region, bucket, access_key_id, secret_access_key_enc, key_version, is_active)
			VALUES ($1,$2,$3,$4,$5,$6,$7,1,true)
			ON CONFLICT (name) DO UPDATE SET
				provider = EXCLUDED.provider,
				endpoint = EXCLUDED.endpoint,
				region = EXCLUDED.region,
				bucket = EXCLUDED.bucket,
				access_key_id = EXCLUDED.access_key_id,
				secret_access_key_enc = EXCLUDED.secret_access_key_enc,
				is_active = true,
				updated_at = NOW()
			RETURNING id`,
			name, provider, endpoint, region, bucket, accessKeyID, enc,
		).Scan(&dbID); err == nil && dbID > 0 {
			c.ID = dbID
			if dbID >= m.nextCred {
				m.nextCred = dbID + 1
			}
		}
	}
	if existingID > 0 && existingID != c.ID {
		delete(m.creds, existingID)
	}
	m.creds[c.ID] = c
	m.mu.Unlock()
	return c, nil
}

// GetDecryptedSecret returns the decrypted secret for credential id.
func (m *Manager) GetDecryptedSecret(id int64) (string, error) {
	m.mu.RLock()
	c, ok := m.creds[id]
	m.mu.RUnlock()
	if !ok {
		return "", ErrNotFound
	}
	return DecryptSecret(m.masterKey, c.SecretEnc)
}

// ListCredentials returns all stored credentials with masked AccessKeyIDs (never secrets).
func (m *Manager) ListCredentials() []Credential {
	m.mu.RLock()
	defer m.mu.RUnlock()
	out := make([]Credential, 0, len(m.creds))
	for _, c := range m.creds {
		cp := *c
		cp.AccessKeyID = maskAccessKey(cp.AccessKeyID)
		cp.SecretEnc = ""
		out = append(out, cp)
	}
	return out
}

// GetCredential returns a single credential by id (with masked AccessKeyID).
func (m *Manager) GetCredential(id int64) (*Credential, error) {
	c, err := m.GetCredentialRaw(id)
	if err != nil {
		return nil, err
	}
	c.AccessKeyID = maskAccessKey(c.AccessKeyID)
	return c, nil
}

// GetCredentialRaw returns a copy of credential id with unmasked AccessKeyID for internal driver construction.
func (m *Manager) GetCredentialRaw(id int64) (*Credential, error) {
	m.mu.RLock()
	defer m.mu.RUnlock()
	c, ok := m.creds[id]
	if !ok {
		return nil, ErrNotFound
	}
	cp := *c
	cp.SecretEnc = ""
	return &cp, nil
}

// DeleteCredential deletes a stored credential by id.
func (m *Manager) DeleteCredential(id int64) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if _, ok := m.creds[id]; !ok {
		return ErrNotFound
	}
	delete(m.creds, id)
	if m.db != nil {
		_, _ = m.db.Exec(`DELETE FROM storage_credentials WHERE id=$1`, id)
	}
	return nil
}

func maskAccessKey(k string) string {
	if len(k) <= 6 {
		return "****"
	}
	return k[:4] + "****" + k[len(k)-2:]
}

// StoragePolicy holds ACL and Data Security (Hotlink/CORS/TLS) settings for an external storage.
type StoragePolicy struct {
	ACL               string    `json:"acl"`
	BlockPublicAccess bool      `json:"block_public_access"`
	BucketPolicyJSON  string    `json:"bucket_policy_json"`
	AllowEmptyReferer bool      `json:"allow_empty_referer"`
	RefererWhitelist  []string  `json:"referer_whitelist"`
	RefererBlacklist  []string  `json:"referer_blacklist"`
	CORSAllowedOrigin string    `json:"cors_allowed_origins"`
	CORSAllowedMethod string    `json:"cors_allowed_methods"`
	CORSAllowedHeader string    `json:"cors_allowed_headers"`
	CORSMaxAgeSeconds int       `json:"cors_max_age_seconds"`
	MinTLSVersion     string    `json:"min_tls_version"`
	ForceHTTPS        bool      `json:"force_https"`
	UpdatedAt         time.Time `json:"updated_at"`
}

// DefaultStoragePolicy returns secure defaults modeled after Aliyun OSS console.
func DefaultStoragePolicy() StoragePolicy {
	return StoragePolicy{
		ACL:               "private",
		BlockPublicAccess: true,
		BucketPolicyJSON:  "{}",
		AllowEmptyReferer: true,
		RefererWhitelist:  []string{},
		RefererBlacklist:  []string{},
		CORSAllowedOrigin: "*",
		CORSAllowedMethod: "GET,HEAD",
		CORSAllowedHeader: "*",
		CORSMaxAgeSeconds: 600,
		MinTLSVersion:     "TLSv1.2",
		ForceHTTPS:        true,
		UpdatedAt:         time.Now().UTC(),
	}
}

// GetStoragePolicy loads the policy for external storage id, returning secure defaults if unset.
func (m *Manager) GetStoragePolicy(storageID int64) StoragePolicy {
	key := "external_storage_policy:" + strconv.FormatInt(storageID, 10)
	m.mu.RLock()
	raw := m.configs[key]
	m.mu.RUnlock()
	if raw == "" {
		return DefaultStoragePolicy()
	}
	var p StoragePolicy
	if err := json.Unmarshal([]byte(raw), &p); err != nil {
		return DefaultStoragePolicy()
	}
	if p.RefererWhitelist == nil {
		p.RefererWhitelist = []string{}
	}
	if p.RefererBlacklist == nil {
		p.RefererBlacklist = []string{}
	}
	return p
}

// SaveStoragePolicy persists the policy for external storage id.
func (m *Manager) SaveStoragePolicy(storageID int64, p StoragePolicy) error {
	p.UpdatedAt = time.Now().UTC()
	if p.ACL == "" {
		p.ACL = "private"
	}
	if p.MinTLSVersion == "" {
		p.MinTLSVersion = "TLSv1.2"
	}
	raw, err := json.Marshal(p)
	if err != nil {
		return err
	}
	key := "external_storage_policy:" + strconv.FormatInt(storageID, 10)
	m.SetConfig(key, string(raw), "json", "External storage ACL and security policy")
	return nil
}
