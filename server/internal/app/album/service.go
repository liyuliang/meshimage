package album

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"database/sql"
	"encoding/hex"
	"errors"
	"fmt"
	"math/bits"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

var (
	ErrNotFound          = errors.New("resource not found")
	ErrPermissionDenied  = errors.New("permission denied")
	ErrAlreadyExists     = errors.New("already exists")
	ErrInvalidInput      = errors.New("invalid input")
	ErrQuotaExceeded       = errors.New("user storage quota exceeded")
	DefaultUserQuotaBytes  = int64(5 * 1024 * 1024 * 1024)
	DefaultAdminQuotaBytes = int64(50 * 1024 * 1024 * 1024)
	DefaultArchiveDays     = 180
	ScreenshotArchiveDay = 60
	ArchiveMinHoldDays   = 60
)

// CommitRequest registers a backed-up photo/video/Live Photo into the album layer.
type CommitRequest struct {
	OwnerID           int64         `json:"owner_id"`
	DeviceID          string        `json:"device_id"`
	MediaType         MediaType     `json:"media_type"`
	AssetCategory     AssetCategory `json:"asset_category"`
	MimeType          string        `json:"mime_type"`
	OriginalFilename  string        `json:"original_filename"`
	IsAnimated        bool          `json:"is_animated"`
	IsScreenshot      bool          `json:"is_screenshot"`
	PrimaryObjectHash string        `json:"primary_object_hash"`
	PairedVideoHash   string        `json:"paired_video_hash"`
	ThumbSMHash       string        `json:"thumb_sm_hash"`
	ThumbMDHash       string        `json:"thumb_md_hash"`
	SizeBytes         int64         `json:"size_bytes"`
	Width             int           `json:"width"`
	Height            int           `json:"height"`
	DurationMs        int           `json:"duration_ms"`
	PHash             uint64        `json:"phash"`
	Format            string        `json:"format"`
	Location          string        `json:"location"`
	Latitude          *float64      `json:"latitude"`
	Longitude         *float64      `json:"longitude"`
	ExifJSON          string        `json:"exif_json"`
	AlbumGroup        string        `json:"album_group"`
	CapturedAt        *time.Time    `json:"captured_at"`
}

// Service implements album backup, group sharing, similarity clustering, and archive lifecycle logic.
type Service struct {
	mu          sync.RWMutex
	db          *sql.DB
	nextUserID  int64
	nextGroupID int64
	nextAssetID int64

	users       map[int64]*User
	groups      map[int64]*Group
	members     map[int64]map[int64]*GroupMember // groupID -> userID -> member
	assets      map[int64]*MediaAsset
	hashIndex   map[string]bool                  // known primary object hashes for batch-check
	publicHash  map[int64]map[string]bool        // ownerID -> public hash set for per-user batch-check
	groupShares map[int64]map[int64]bool         // groupID -> assetID -> shared
}

// NewService creates an in-memory album application service.
func NewService() *Service {
	svc, _ := NewServiceWithDB(nil)
	return svc
}

// NewServiceWithDB creates an album service backed by PostgreSQL, loading existing users, groups, and assets.
func NewServiceWithDB(db *sql.DB) (*Service, error) {
	s := &Service{
		db:          db,
		nextUserID:  1,
		nextGroupID: 1,
		nextAssetID: 1,
		users:       make(map[int64]*User),
		groups:      make(map[int64]*Group),
		members:     make(map[int64]map[int64]*GroupMember),
		assets:      make(map[int64]*MediaAsset),
		hashIndex:   make(map[string]bool),
		publicHash:  make(map[int64]map[string]bool),
		groupShares: make(map[int64]map[int64]bool),
	}
	if db == nil {
		return s, nil
	}

	uRows, err := db.Query(`SELECT id, username, COALESCE(password_hash,''), COALESCE(private_pin_hash,''), COALESCE(oidc_sub,''), COALESCE(email,''), COALESCE(avatar_url,''), COALESCE(role,'user'), COALESCE(tier,'free'), COALESCE(pinned_storage_id,''), COALESCE(last_login_ip,''), COALESCE(last_login_region,''), last_login_at, quota_bytes, used_bytes, created_at FROM users`)
	if err != nil {
		return nil, err
	}
	for uRows.Next() {
		var u User
		if err := uRows.Scan(&u.ID, &u.Username, &u.PasswordHash, &u.PrivatePinHash, &u.OIDCSub, &u.Email, &u.AvatarURL, &u.Role, &u.Tier, &u.PinnedStorageID, &u.LastLoginIP, &u.LastLoginRegion, &u.LastLoginAt, &u.QuotaBytes, &u.UsedBytes, &u.CreatedAt); err != nil {
			_ = uRows.Close()
			return nil, err
		}
		u.HasPrivatePin = u.PrivatePinHash != ""
		if u.Role == "" || u.Role == "member" {
			u.Role = "user"
		}
		if u.Tier == "" {
			u.Tier = "free"
		}
		s.users[u.ID] = &u
		if u.ID >= s.nextUserID {
			s.nextUserID = u.ID + 1
		}
	}
	_ = uRows.Close()

	gRows, err := db.Query(`SELECT id, name, creator_id, COALESCE(invite_code,''), created_at FROM user_groups`)
	if err != nil {
		return nil, err
	}
	for gRows.Next() {
		var g Group
		if err := gRows.Scan(&g.ID, &g.Name, &g.CreatorID, &g.InviteCode, &g.CreatedAt); err != nil {
			_ = gRows.Close()
			return nil, err
		}
		s.groups[g.ID] = &g
		s.members[g.ID] = make(map[int64]*GroupMember)
		s.groupShares[g.ID] = make(map[int64]bool)
		if g.ID >= s.nextGroupID {
			s.nextGroupID = g.ID + 1
		}
	}
	_ = gRows.Close()

	mRows, err := db.Query(`SELECT group_id, user_id, role, can_restore, joined_at FROM group_members`)
	if err != nil {
		return nil, err
	}
	for mRows.Next() {
		var m GroupMember
		if err := mRows.Scan(&m.GroupID, &m.UserID, &m.Role, &m.CanRestore, &m.JoinedAt); err != nil {
			_ = mRows.Close()
			return nil, err
		}
		if s.members[m.GroupID] == nil {
			s.members[m.GroupID] = make(map[int64]*GroupMember)
		}
		s.members[m.GroupID][m.UserID] = &m
	}
	_ = mRows.Close()

	aRows, err := db.Query(`
		SELECT id, owner_id, COALESCE(device_id,''), media_type, asset_category, mime_type, original_filename,
		       is_animated, is_screenshot, COALESCE(is_private, FALSE), BTRIM(primary_object_hash), COALESCE(BTRIM(paired_video_hash),''),
		       COALESCE(BTRIM(thumb_sm_hash),''), COALESCE(BTRIM(thumb_md_hash),''),
		       access_path, thumb_sm_path, thumb_md_path, COALESCE(paired_video_path,''),
		       COALESCE(size_bytes,0), COALESCE(width,0), COALESCE(height,0), COALESCE(duration_ms,0), COALESCE(phash,0),
		       COALESCE(format,''), COALESCE(location,''), latitude, longitude, COALESCE(exif_json::text,'{}'), COALESCE(album_group,'camera'),
		       captured_at, uploaded_at, archive_after_at, is_deleted, deleted_at, purge_after_at
		FROM media_assets`)
	if err != nil {
		return nil, err
	}
	for aRows.Next() {
		var a MediaAsset
		var phash int64
		if err := aRows.Scan(
			&a.ID, &a.OwnerID, &a.DeviceID, &a.MediaType, &a.AssetCategory, &a.MimeType, &a.OriginalFilename,
			&a.IsAnimated, &a.IsScreenshot, &a.IsPrivate, &a.PrimaryObjectHash, &a.PairedVideoHash,
			&a.ThumbSMHash, &a.ThumbMDHash,
			&a.AccessPath, &a.ThumbSMPath, &a.ThumbMDPath, &a.PairedVideoPath,
			&a.SizeBytes, &a.Width, &a.Height, &a.DurationMs, &phash,
			&a.Format, &a.Location, &a.Latitude, &a.Longitude, &a.ExifJSON, &a.AlbumGroup,
			&a.CapturedAt, &a.UploadedAt, &a.ArchiveAfterAt, &a.IsDeleted, &a.DeletedAt, &a.PurgeAfterAt,
		); err != nil {
			_ = aRows.Close()
			return nil, err
		}
		a.PrimaryObjectHash = strings.TrimSpace(a.PrimaryObjectHash)
		a.PairedVideoHash = strings.TrimSpace(a.PairedVideoHash)
		a.ThumbSMHash = strings.TrimSpace(a.ThumbSMHash)
		a.ThumbMDHash = strings.TrimSpace(a.ThumbMDHash)
		if a.PairedVideoHash == "" {
			a.PairedVideoPath = ""
		}
		if a.SizeBytes < 0 {
			a.SizeBytes = 0
		}
		a.PHash = uint64(phash)
		a.StorageTier = "STANDARD"
		a.RestoreStatus = "NONE"
		s.assets[a.ID] = &a
		s.hashIndex[a.PrimaryObjectHash] = true
		if !a.IsPrivate {
			s.indexPublicHashLocked(a.OwnerID, a.PrimaryObjectHash)
		}
		if a.ID >= s.nextAssetID {
			s.nextAssetID = a.ID + 1
		}
	}
	_ = aRows.Close()

	shRows, err := db.Query(`SELECT group_id, asset_id FROM group_shared_assets`)
	if err != nil {
		return nil, err
	}
	for shRows.Next() {
		var gid, aid int64
		if err := shRows.Scan(&gid, &aid); err != nil {
			_ = shRows.Close()
			return nil, err
		}
		if s.groupShares[gid] == nil {
			s.groupShares[gid] = make(map[int64]bool)
		}
		s.groupShares[gid][aid] = true
	}
	_ = shRows.Close()
	return s, nil
}

// CreateUser registers a new ordinary album user with a default 5GB quota.
func (s *Service) CreateUser(username string, quotaBytes int64) (*User, error) {
	return s.CreateUserWithAuth(username, "", "user", quotaBytes)
}

// CreateUserWithAuth registers a user with optional password, role ("admin" or "user"), and quota.
func (s *Service) CreateUserWithAuth(username, passwordPlain, role string, quotaBytes int64) (*User, error) {
	if username == "" {
		return nil, ErrInvalidInput
	}
	if role != "admin" {
		role = "user"
	}
	if quotaBytes <= 0 {
		quotaBytes = DefaultUserQuotaBytes
	}
	var hash string
	if passwordPlain != "" {
		var err error
		hash, err = hashPassword(passwordPlain)
		if err != nil {
			return nil, err
		}
	}
	s.mu.Lock()
	defer s.mu.Unlock()

	for _, u := range s.users {
		if u.Username == username {
			return nil, ErrAlreadyExists
		}
	}
	u := &User{
		ID:           s.nextUserID,
		Username:     username,
		PasswordHash: hash,
		Role:         role,
		Tier:         "free",
		QuotaBytes:   quotaBytes,
		CreatedAt:    time.Now().UTC(),
	}
	s.nextUserID++
	s.users[u.ID] = u
	if s.db != nil {
		_ = s.db.QueryRow(`
			INSERT INTO users (username, password_hash, role, tier, quota_bytes, used_bytes, created_at)
			VALUES ($1,$2,$3,$4,$5,0,$6) RETURNING id`,
			u.Username, u.PasswordHash, u.Role, u.Tier, u.QuotaBytes, u.CreatedAt,
		).Scan(&u.ID)
	}
	cp := *u
	return &cp, nil
}

// GetUser returns a user by ID.
func (s *Service) GetUser(id int64) (*User, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	u, ok := s.users[id]
	if !ok {
		return nil, ErrNotFound
	}
	cp := *u
	return &cp, nil
}

// UserCount returns the number of registered users.
func (s *Service) UserCount() int {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return len(s.users)
}

// EnsureInitialAdmin creates an initial admin account with a salted password hash if no users exist.
func (s *Service) EnsureInitialAdmin(username, passwordPlain string, quotaBytes int64) (bool, *User, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.users) > 0 {
		for _, u := range s.users {
			if u.Role == "admin" || u.Username == username {
				cp := *u
				return false, &cp, nil
			}
		}
		return false, nil, nil
	}
	if username == "" {
		username = "admin"
	}
	if quotaBytes <= 0 {
		quotaBytes = 50 * 1024 * 1024 * 1024
	}
	hash, err := hashPassword(passwordPlain)
	if err != nil {
		return false, nil, err
	}
	id := s.nextUserID
	s.nextUserID++
	u := &User{
		ID:           id,
		Username:     username,
		PasswordHash: hash,
		Role:         "admin",
		QuotaBytes:   quotaBytes,
		CreatedAt:    time.Now().UTC(),
	}
	if s.db != nil {
		err := s.db.QueryRow(
			`INSERT INTO users (username, password_hash, role, quota_bytes, used_bytes) VALUES ($1,$2,$3,$4,0) RETURNING id`,
			u.Username, u.PasswordHash, u.Role, u.QuotaBytes,
		).Scan(&u.ID)
		if err != nil {
			return false, nil, err
		}
		if u.ID >= s.nextUserID {
			s.nextUserID = u.ID + 1
		}
	}
	s.users[u.ID] = u
	cp := *u
	return true, &cp, nil
}

// VerifyPassword checks username + plaintext password against stored salted SHA-256 hash.
func (s *Service) VerifyPassword(username, passwordPlain string) (*User, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	for _, u := range s.users {
		if u.Username == username {
			if u.PasswordHash == "" {
				return nil, ErrInvalidInput
			}
			if !checkPassword(passwordPlain, u.PasswordHash) {
				return nil, ErrPermissionDenied
			}
			cp := *u
			return &cp, nil
		}
	}
	return nil, ErrNotFound
}

func hashPassword(plain string) (string, error) {
	salt := make([]byte, 16)
	if _, err := rand.Read(salt); err != nil {
		return "", err
	}
	sum := sha256.Sum256(append(salt, []byte(plain)...))
	return "sha256$" + hex.EncodeToString(salt) + "$" + hex.EncodeToString(sum[:]), nil
}

func checkPassword(plain, encoded string) bool {
	parts := strings.Split(encoded, "$")
	if len(parts) != 3 || parts[0] != "sha256" {
		return false
	}
	salt, err := hex.DecodeString(parts[1])
	if err != nil {
		return false
	}
	expected, err := hex.DecodeString(parts[2])
	if err != nil {
		return false
	}
	sum := sha256.Sum256(append(salt, []byte(plain)...))
	return subtle.ConstantTimeCompare(sum[:], expected) == 1
}

// FindOrCreateByOIDC maps a Logto OIDC `sub` claim to an ordinary local User (JIT provisioning, default 5GB).
func (s *Service) FindOrCreateByOIDC(sub, username, email, avatarURL string, defaultQuota int64) (*User, error) {
	if sub == "" {
		return nil, ErrInvalidInput
	}
	if defaultQuota <= 0 {
		defaultQuota = DefaultUserQuotaBytes
	}
	if username == "" {
		if email != "" {
			username = email
		} else {
			username = "oidc_" + sub
		}
	}

	s.mu.Lock()
	defer s.mu.Unlock()

	for _, u := range s.users {
		if u.OIDCSub == sub {
			if email != "" {
				u.Email = email
			}
			if avatarURL != "" {
				u.AvatarURL = avatarURL
			}
			if s.db != nil {
				_, _ = s.db.Exec(`UPDATE users SET email=$1, avatar_url=$2 WHERE id=$3`, u.Email, u.AvatarURL, u.ID)
			}
			cp := *u
			return &cp, nil
		}
	}

	for _, u := range s.users {
		if u.Username == username {
			n := len(sub)
			if n > 6 {
				n = 6
			}
			username = fmt.Sprintf("%s_%s", username, sub[:n])
			break
		}
	}

	id := s.nextUserID
	s.nextUserID++
	role := "user"
	u := &User{
		ID:         id,
		Username:   username,
		OIDCSub:    sub,
		Email:      email,
		AvatarURL:  avatarURL,
		Role:       role,
		Tier:       "free",
		QuotaBytes: defaultQuota,
		CreatedAt:  time.Now().UTC(),
	}
	if s.db != nil {
		err := s.db.QueryRow(
			`INSERT INTO users (username, password_hash, oidc_sub, email, avatar_url, role, quota_bytes, used_bytes) VALUES ($1,'',$2,$3,$4,$5,$6,0) RETURNING id`,
			u.Username, u.OIDCSub, u.Email, u.AvatarURL, u.Role, u.QuotaBytes,
		).Scan(&u.ID)
		if err != nil {
			return nil, err
		}
		if u.ID >= s.nextUserID {
			s.nextUserID = u.ID + 1
		}
	}
	s.users[u.ID] = u
	cp := *u
	return &cp, nil
}

// CreateGroup creates a shared album group and adds creator as OWNER with restore permission.
func (s *Service) CreateGroup(creatorID int64, name string) (*Group, error) {
	if name == "" {
		return nil, ErrInvalidInput
	}
	s.mu.Lock()
	defer s.mu.Unlock()

	if _, ok := s.users[creatorID]; !ok {
		return nil, ErrNotFound
	}
	now := time.Now().UTC()
	g := &Group{
		ID:         s.nextGroupID,
		Name:       name,
		CreatorID:  creatorID,
		InviteCode: fmt.Sprintf("GRP-%d-%d", s.nextGroupID, now.Unix()%10000),
		CreatedAt:  now,
	}
	s.nextGroupID++
	s.groups[g.ID] = g
	s.members[g.ID] = map[int64]*GroupMember{
		creatorID: {
			GroupID:    g.ID,
			UserID:     creatorID,
			Role:       RoleOwner,
			CanRestore: true,
			JoinedAt:   now,
		},
	}
	s.groupShares[g.ID] = make(map[int64]bool)
	return g, nil
}

// AddGroupMember adds or updates a member in a group.
func (s *Service) AddGroupMember(groupID, userID int64, role GroupRole, canRestore bool) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	if _, ok := s.groups[groupID]; !ok {
		return ErrNotFound
	}
	if _, ok := s.users[userID]; !ok {
		return ErrNotFound
	}
	if role == "" {
		role = RoleMember
	}
	s.members[groupID][userID] = &GroupMember{
		GroupID:    groupID,
		UserID:     userID,
		Role:       role,
		CanRestore: canRestore,
		JoinedAt:   time.Now().UTC(),
	}
	return nil
}

// BatchCheck returns which hashes from the given list already exist in the system (for instant dedup).
func (s *Service) BatchCheck(hashes []string) []string {
	s.mu.RLock()
	defer s.mu.RUnlock()

	existing := make([]string, 0)
	for _, h := range hashes {
		if s.hashIndex[h] {
			existing = append(existing, h)
		}
	}
	return existing
}

// UserNamespace returns the OSS/storage namespace dedicated to a user.
func UserNamespace(ownerID int64) string {
	if ownerID <= 0 {
		return ""
	}
	return fmt.Sprintf("u_%d", ownerID)
}

// BatchCheckForUser returns public hashes already owned by ownerID (per-user namespace dedup).
func (s *Service) BatchCheckForUser(ownerID int64, hashes []string) []string {
	s.mu.RLock()
	defer s.mu.RUnlock()

	existing := make([]string, 0)
	owned := s.publicHash[ownerID]
	for _, h := range hashes {
		if owned != nil && owned[h] {
			existing = append(existing, h)
		}
	}
	return existing
}

func (s *Service) indexPublicHashLocked(ownerID int64, hash string) {
	if ownerID <= 0 || hash == "" {
		return
	}
	if s.publicHash[ownerID] == nil {
		s.publicHash[ownerID] = make(map[string]bool)
	}
	s.publicHash[ownerID][hash] = true
}

func (s *Service) unindexPublicHashLocked(ownerID int64, hash string) {
	if owned := s.publicHash[ownerID]; owned != nil {
		delete(owned, hash)
	}
}

// CommitAsset records a new media asset with abstract access paths and 6-month archive schedule.
func (s *Service) CommitAsset(req CommitRequest) (*MediaAsset, error) {
	req.PrimaryObjectHash = strings.TrimSpace(req.PrimaryObjectHash)
	req.PairedVideoHash = strings.TrimSpace(req.PairedVideoHash)
	req.ThumbSMHash = strings.TrimSpace(req.ThumbSMHash)
	req.ThumbMDHash = strings.TrimSpace(req.ThumbMDHash)
	if req.OwnerID <= 0 || req.PrimaryObjectHash == "" {
		return nil, ErrInvalidInput
	}
	s.mu.Lock()
	defer s.mu.Unlock()

	u, ok := s.users[req.OwnerID]
	if !ok {
		return nil, ErrNotFound
	}

	// Idempotent deduplication per account + exact SHA-256 content hash:
	// when the same account re-uploads an identical file from another device,
	// return the existing active asset without creating duplicates or re-charging quota.
		for _, existing := range s.assets {
			if existing != nil && !existing.IsDeleted && !existing.IsPrivate && existing.OwnerID == req.OwnerID && existing.PrimaryObjectHash == req.PrimaryObjectHash {
			updated := backfillAssetMetadata(existing, req)
			if updated && s.db != nil {
				_, _ = s.db.Exec(`
					UPDATE media_assets SET
						media_type = $1, paired_video_hash = $2, paired_video_path = $3,
						thumb_sm_hash = $4, thumb_md_hash = $5,
						width = $6, height = $7, duration_ms = $8, phash = $9,
						location = $10, latitude = $11, longitude = $12,
						exif_json = $13, captured_at = $14
					WHERE id = $15`,
					string(existing.MediaType), existing.PairedVideoHash, existing.PairedVideoPath,
					existing.ThumbSMHash, existing.ThumbMDHash,
					existing.Width, existing.Height, existing.DurationMs, int64(existing.PHash),
					existing.Location, existing.Latitude, existing.Longitude,
					existing.ExifJSON, existing.CapturedAt, existing.ID,
				)
			}
			return existing, nil
		}
	}

	if u.QuotaBytes > 0 && u.UsedBytes+req.SizeBytes > u.QuotaBytes {
		return nil, ErrQuotaExceeded
	}
	if req.MediaType == "" {
		req.MediaType = MediaPhoto
	}
	if req.AssetCategory == "" {
		if req.IsScreenshot {
			req.AssetCategory = CategoryScreenshot
		} else {
			req.AssetCategory = CategoryCamera
		}
	}
	if req.AssetCategory == CategoryScreenshot {
		req.IsScreenshot = true
	}
	format := strings.ToUpper(strings.TrimSpace(req.Format))
	if format == "" {
		format = inferMediaFormat(req.MimeType, req.OriginalFilename)
	}
	location := strings.TrimSpace(req.Location)
	if location == "" && req.Latitude != nil && req.Longitude != nil {
		location = fmt.Sprintf("%.4f, %.4f", *req.Latitude, *req.Longitude)
	}
	exifJSON := strings.TrimSpace(req.ExifJSON)
	if exifJSON == "" {
		exifJSON = "{}"
	}
	albumGroup := classifySmartAlbumGroup(req)
	if albumGroup == AlbumGroupScreenshot {
		req.IsScreenshot = true
		req.AssetCategory = CategoryScreenshot
	}

	now := time.Now().UTC()
	archiveDays := DefaultArchiveDays
	if req.IsScreenshot {
		archiveDays = ScreenshotArchiveDay
	}

	id := s.nextAssetID
	s.nextAssetID++

	asset := &MediaAsset{
		ID:                id,
		OwnerID:           req.OwnerID,
		DeviceID:          req.DeviceID,
		MediaType:         req.MediaType,
		AssetCategory:     req.AssetCategory,
		MimeType:          req.MimeType,
		OriginalFilename:  req.OriginalFilename,
		IsAnimated:        req.IsAnimated,
		IsScreenshot:      req.IsScreenshot,
		PrimaryObjectHash: req.PrimaryObjectHash,
		PairedVideoHash:   req.PairedVideoHash,
		ThumbSMHash:       req.ThumbSMHash,
		ThumbMDHash:       req.ThumbMDHash,
		AccessPath:        fmt.Sprintf("/media/v1/assets/%d/original", id),
		ThumbSMPath:       fmt.Sprintf("/media/v1/assets/%d/thumb_sm", id),
		ThumbMDPath:       fmt.Sprintf("/media/v1/assets/%d/thumb_md", id),
		SizeBytes:         req.SizeBytes,
		Width:             req.Width,
		Height:            req.Height,
		DurationMs:        req.DurationMs,
		PHash:             req.PHash,
		Format:            format,
		Location:          location,
		Latitude:          req.Latitude,
		Longitude:         req.Longitude,
		ExifJSON:          exifJSON,
		AlbumGroup:        albumGroup,
		StorageTier:       "STANDARD",
		RestoreStatus:     "NONE",
		CapturedAt:        req.CapturedAt,
		UploadedAt:        now,
		ArchiveAfterAt:    now.Add(time.Duration(archiveDays) * 24 * time.Hour),
	}
	if req.MediaType == MediaLivePhoto && req.PairedVideoHash != "" {
		asset.PairedVideoPath = fmt.Sprintf("/media/v1/assets/%d/motion", id)
	}

	s.assets[id] = asset
	s.hashIndex[req.PrimaryObjectHash] = true
	s.indexPublicHashLocked(req.OwnerID, req.PrimaryObjectHash)
	u.UsedBytes += req.SizeBytes
	if s.db != nil {
		_, _ = s.db.Exec(`
			INSERT INTO media_assets (
				owner_id, device_id, media_type, asset_category, mime_type, original_filename,
				is_animated, is_screenshot, primary_object_hash, paired_video_hash,
				thumb_sm_hash, thumb_md_hash, access_path, thumb_sm_path, thumb_md_path, paired_video_path,
				size_bytes, width, height, duration_ms, phash, format, location, latitude, longitude, exif_json, album_group,
				captured_at, uploaded_at, archive_after_at
			) VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$20,$21,$22,$23,$24,$25,$26,$27,$28,$29,$30)`,
			asset.OwnerID, asset.DeviceID, string(asset.MediaType), string(asset.AssetCategory), asset.MimeType, asset.OriginalFilename,
			asset.IsAnimated, asset.IsScreenshot, asset.PrimaryObjectHash, asset.PairedVideoHash,
			asset.ThumbSMHash, asset.ThumbMDHash, asset.AccessPath, asset.ThumbSMPath, asset.ThumbMDPath, asset.PairedVideoPath,
			asset.SizeBytes, asset.Width, asset.Height, asset.DurationMs, int64(asset.PHash), asset.Format, asset.Location, asset.Latitude, asset.Longitude, asset.ExifJSON, asset.AlbumGroup,
			asset.CapturedAt, asset.UploadedAt, asset.ArchiveAfterAt,
		)
		_, _ = s.db.Exec(`UPDATE users SET used_bytes = $1 WHERE id = $2`, u.UsedBytes, u.ID)
	}
	return asset, nil
}

func backfillAssetMetadata(existing *MediaAsset, req CommitRequest) bool {
	updated := false
	reqThumbSM := strings.TrimSpace(req.ThumbSMHash)
	reqThumbMD := strings.TrimSpace(req.ThumbMDHash)
	reqPaired := strings.TrimSpace(req.PairedVideoHash)
	if strings.TrimSpace(existing.ThumbSMHash) == "" && reqThumbSM != "" {
		existing.ThumbSMHash = reqThumbSM
		updated = true
	}
	if strings.TrimSpace(existing.ThumbMDHash) == "" && reqThumbMD != "" {
		existing.ThumbMDHash = reqThumbMD
		updated = true
	}
	if strings.TrimSpace(existing.PairedVideoHash) == "" && reqPaired != "" {
		existing.PairedVideoHash = reqPaired
		existing.PairedVideoPath = fmt.Sprintf("/media/v1/assets/%d/motion", existing.ID)
		if existing.MediaType == "" || existing.MediaType == MediaPhoto {
			existing.MediaType = MediaLivePhoto
		}
		updated = true
	}
	if existing.Width == 0 && req.Width > 0 {
		existing.Width = req.Width
		updated = true
	}
	if existing.Height == 0 && req.Height > 0 {
		existing.Height = req.Height
		updated = true
	}
	if existing.DurationMs == 0 && req.DurationMs > 0 {
		existing.DurationMs = req.DurationMs
		updated = true
	}
	if existing.PHash == 0 && req.PHash != 0 {
		existing.PHash = req.PHash
		updated = true
	}
	if existing.CapturedAt == nil && req.CapturedAt != nil {
		t := *req.CapturedAt
		existing.CapturedAt = &t
		updated = true
	}
	if existing.Location == "" && strings.TrimSpace(req.Location) != "" {
		existing.Location = strings.TrimSpace(req.Location)
		updated = true
	}
	if existing.Latitude == nil && req.Latitude != nil && req.Longitude != nil {
		lat, lng := *req.Latitude, *req.Longitude
		existing.Latitude = &lat
		existing.Longitude = &lng
		if existing.Location == "" {
			existing.Location = fmt.Sprintf("%.4f, %.4f", lat, lng)
		}
		updated = true
	}
	trimmedExif := strings.TrimSpace(req.ExifJSON)
	if (existing.ExifJSON == "" || existing.ExifJSON == "{}") && trimmedExif != "" && trimmedExif != "{}" {
		existing.ExifJSON = trimmedExif
		updated = true
	}
	return updated
}

// ShareAssetsToGroup zero-copy shares assets owned by actorID into groupID.
func (s *Service) ShareAssetsToGroup(actorID, groupID int64, assetIDs []int64) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	if _, ok := s.groups[groupID]; !ok {
		return 0, ErrNotFound
	}
	member, ok := s.members[groupID][actorID]
	if !ok || member.Role == RoleViewer {
		return 0, ErrPermissionDenied
	}

	sharedCount := 0
	for _, aid := range assetIDs {
		a, ok := s.assets[aid]
		if !ok || a.IsDeleted || a.IsPrivate || a.OwnerID != actorID {
			continue
		}
		s.groupShares[groupID][aid] = true
		sharedCount++
	}
	return sharedCount, nil
}

// SyncChanges returns assets for a user or group after cursorID, optionally excluding screenshots.
func (s *Service) SyncChanges(userID, groupID, cursorID int64, excludeScreenshots bool) ([]MediaAsset, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	if groupID > 0 {
		if _, ok := s.members[groupID][userID]; !ok {
			return nil, ErrPermissionDenied
		}
	}

	var out []MediaAsset
	for id := int64(1); id < s.nextAssetID; id++ {
		if id <= cursorID {
			continue
		}
		a, ok := s.assets[id]
		if !ok || a.IsDeleted || a.IsPrivate {
			continue
		}
		if groupID > 0 {
			if !s.groupShares[groupID][id] {
				continue
			}
		} else if a.OwnerID != userID {
			continue
		}
		if excludeScreenshots && a.IsScreenshot {
			continue
		}
		out = append(out, *a)
	}
	return out, nil
}

// FindSimilarGroups clusters visually similar photos or videos for a user with zero cloud AI cost.
func (s *Service) FindSimilarGroups(userID int64) []SimilarGroup {
	s.mu.RLock()
	defer s.mu.RUnlock()

	var userAssets []MediaAsset
	for id := int64(1); id < s.nextAssetID; id++ {
		a, ok := s.assets[id]
		if !ok || a.IsDeleted || a.IsPrivate || a.OwnerID != userID || a.PHash == 0 {
			continue
		}
		userAssets = append(userAssets, *a)
	}

	visited := make([]bool, len(userAssets))
	var groups []SimilarGroup
	for i := range userAssets {
		if visited[i] {
			continue
		}
		cluster := []MediaAsset{userAssets[i]}
		visited[i] = true
		for j := i + 1; j < len(userAssets); j++ {
			if visited[j] {
				continue
			}
			if areSimilar(userAssets[i], userAssets[j]) {
				cluster = append(cluster, userAssets[j])
				visited[j] = true
			}
		}
		if len(cluster) > 1 {
			best := cluster[0]
			for _, c := range cluster[1:] {
				if c.SizeBytes > best.SizeBytes {
					best = c
				}
			}
			groups = append(groups, SimilarGroup{
				RecommendedKeepID: best.ID,
				Assets:            cluster,
			})
		}
	}
	return groups
}

func areSimilar(a, b MediaAsset) bool {
	if bits.OnesCount64(a.PHash^b.PHash) > 6 {
		return false
	}
	if a.MediaType == MediaVideo && b.MediaType == MediaVideo {
		diff := a.DurationMs - b.DurationMs
		if diff < 0 {
			diff = -diff
		}
		return diff <= 1000
	}
	if a.CapturedAt != nil && b.CapturedAt != nil {
		diff := a.CapturedAt.Sub(*b.CapturedAt)
		if diff < 0 {
			diff = -diff
		}
		return diff <= 10*time.Second
	}
	return true
}

// RunArchiveSweep transitions eligible STANDARD assets older than archive_after_at to ARCHIVE.
func (s *Service) RunArchiveSweep(now time.Time) []int64 {
	s.mu.Lock()
	defer s.mu.Unlock()

	var archivedIDs []int64
	for _, a := range s.assets {
		if a.IsDeleted || a.StorageTier != "STANDARD" {
			continue
		}
		if !now.Before(a.ArchiveAfterAt) {
			a.StorageTier = "ARCHIVE"
			archivedIDs = append(archivedIDs, a.ID)
		}
	}
	return archivedIDs
}

// RequestRestore initiates ~1-minute Archive restore if actorID has ownership or group can_restore permission.
func (s *Service) RequestRestore(actorID, assetID int64) (*MediaAsset, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	a, ok := s.assets[assetID]
	if !ok || a.IsDeleted {
		return nil, ErrNotFound
	}
	if a.OwnerID != actorID {
		allowed := false
		for gid, shared := range s.groupShares {
			if !shared[assetID] {
				continue
			}
			if m, ok := s.members[gid][actorID]; ok && m.CanRestore {
				allowed = true
				break
			}
		}
		if !allowed {
			return nil, ErrPermissionDenied
		}
	}

	if a.StorageTier == "ARCHIVE" && a.RestoreStatus == "NONE" {
		a.RestoreStatus = "RESTORING"
	}
	return a, nil
}

// PurgeExpiredAssets removes soft-deleted assets whose purge_after_at <= now.
func (s *Service) PurgeExpiredAssets(now time.Time) []int64 {
	s.mu.Lock()
	defer s.mu.Unlock()

	var purged []int64
	for id, a := range s.assets {
		if a.IsDeleted && a.PurgeAfterAt != nil && !now.Before(*a.PurgeAfterAt) {
			delete(s.assets, id)
			if s.db != nil {
				_, _ = s.db.Exec(`DELETE FROM group_shared_assets WHERE asset_id = $1`, id)
				_, _ = s.db.Exec(`DELETE FROM media_assets WHERE id = $1`, id)
			}
			purged = append(purged, id)
		}
	}
	return purged
}

// GetAsset returns a single non-deleted MediaAsset by ID.
func (s *Service) GetAsset(assetID int64) (*MediaAsset, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	a, ok := s.assets[assetID]
	if !ok || a.IsDeleted {
		return nil, ErrNotFound
	}
	copyAsset := *a
	return &copyAsset, nil
}

// UpdateAsset updates mutable metadata (filename / screenshot flag) for an asset owned by actorID.
func (s *Service) UpdateAsset(actorID, assetID int64, originalFilename string, isScreenshot *bool) (*MediaAsset, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	a, ok := s.assets[assetID]
	if !ok || a.IsDeleted {
		return nil, ErrNotFound
	}
	if a.OwnerID != actorID {
		return nil, ErrPermissionDenied
	}
	if name := strings.TrimSpace(originalFilename); name != "" {
		a.OriginalFilename = name
	}
	if isScreenshot != nil {
		a.IsScreenshot = *isScreenshot
		if *isScreenshot {
			a.AssetCategory = CategoryScreenshot
		} else if a.AssetCategory == CategoryScreenshot {
			a.AssetCategory = CategoryCamera
		}
	}
	if s.db != nil {
		_, _ = s.db.Exec(`UPDATE media_assets SET original_filename = $1, is_screenshot = $2, asset_category = $3 WHERE id = $4`,
			a.OriginalFilename, a.IsScreenshot, string(a.AssetCategory), a.ID)
	}
	cp := *a
	return &cp, nil
}

// BackfillAssetMetadata fills previously missing media metadata fields (EXIF time, dimensions, GPS/location, thumbnails).
func (s *Service) BackfillAssetMetadata(assetID int64, patch CommitRequest) (*MediaAsset, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()

	a, ok := s.assets[assetID]
	if !ok || a.IsDeleted {
		return nil, false
	}
	changed := false
	if (a.CapturedAt == nil || a.CapturedAt.IsZero()) && patch.CapturedAt != nil && !patch.CapturedAt.IsZero() {
		t := patch.CapturedAt.UTC()
		a.CapturedAt = &t
		changed = true
	}
	if (a.Width == 0 || a.Height == 0) && patch.Width > 0 && patch.Height > 0 {
		a.Width = patch.Width
		a.Height = patch.Height
		changed = true
	}
	if a.DurationMs == 0 && patch.DurationMs > 0 {
		a.DurationMs = patch.DurationMs
		changed = true
	}
	if strings.TrimSpace(a.Format) == "" && strings.TrimSpace(patch.Format) != "" {
		a.Format = strings.ToUpper(strings.TrimSpace(patch.Format))
		changed = true
	}
	if strings.TrimSpace(a.MimeType) == "" && strings.TrimSpace(patch.MimeType) != "" {
		a.MimeType = strings.TrimSpace(patch.MimeType)
		changed = true
	}
	if (a.Latitude == nil || a.Longitude == nil) && patch.Latitude != nil && patch.Longitude != nil {
		lat, lng := *patch.Latitude, *patch.Longitude
		a.Latitude = &lat
		a.Longitude = &lng
		changed = true
	}
	if strings.TrimSpace(a.Location) == "" && strings.TrimSpace(patch.Location) != "" {
		a.Location = strings.TrimSpace(patch.Location)
		changed = true
	}
	if (a.ExifJSON == "" || a.ExifJSON == "{}") && strings.TrimSpace(patch.ExifJSON) != "" && patch.ExifJSON != "{}" {
		a.ExifJSON = patch.ExifJSON
		changed = true
	}
	if strings.TrimSpace(a.ThumbSMHash) == "" && strings.TrimSpace(patch.ThumbSMHash) != "" {
		a.ThumbSMHash = strings.TrimSpace(patch.ThumbSMHash)
		changed = true
	}
	if strings.TrimSpace(a.ThumbMDHash) == "" && strings.TrimSpace(patch.ThumbMDHash) != "" {
		a.ThumbMDHash = strings.TrimSpace(patch.ThumbMDHash)
		changed = true
	}
	if changed && s.db != nil {
		_, _ = s.db.Exec(`
			UPDATE media_assets SET
				captured_at = $1, width = $2, height = $3, duration_ms = $4,
				format = $5, mime_type = $6, location = $7, latitude = $8, longitude = $9,
				exif_json = $10, thumb_sm_hash = $11, thumb_md_hash = $12
			WHERE id = $13`,
			a.CapturedAt, a.Width, a.Height, a.DurationMs,
			a.Format, a.MimeType, a.Location, a.Latitude, a.Longitude,
			a.ExifJSON, a.ThumbSMHash, a.ThumbMDHash, a.ID,
		)
	}
	cp := *a
	return &cp, changed
}

// BatchDelete soft-deletes assets and sets purge_after_at to avoid OSS 60-day early-deletion penalties.
func (s *Service) BatchDelete(actorID int64, assetIDs []int64, now time.Time) (immediatePurge []int64, delayedPurge []int64) {
	s.mu.Lock()
	defer s.mu.Unlock()

		for _, aid := range assetIDs {
			a, ok := s.assets[aid]
			if !ok || a.IsDeleted || a.OwnerID != actorID {
				continue
			}
			a.IsDeleted = true
		t := now
		a.DeletedAt = &t
		if u, ok := s.users[actorID]; ok && u.UsedBytes >= a.SizeBytes {
			u.UsedBytes -= a.SizeBytes
			if s.db != nil {
				_, _ = s.db.Exec(`UPDATE users SET used_bytes = $1 WHERE id = $2`, u.UsedBytes, u.ID)
			}
		}

		if a.StorageTier == "STANDARD" {
			a.PurgeAfterAt = &t
			immediatePurge = append(immediatePurge, aid)
		} else {
			minHoldEnd := a.ArchiveAfterAt.Add(time.Duration(ArchiveMinHoldDays) * 24 * time.Hour)
			if !now.Before(minHoldEnd) {
				a.PurgeAfterAt = &t
				immediatePurge = append(immediatePurge, aid)
			} else {
				a.PurgeAfterAt = &minHoldEnd
				delayedPurge = append(delayedPurge, aid)
			}
		}
		if s.db != nil {
			_, _ = s.db.Exec(`UPDATE media_assets SET is_deleted = TRUE, deleted_at = $1, purge_after_at = $2 WHERE id = $3`, a.DeletedAt, a.PurgeAfterAt, a.ID)
		}
	}
	return immediatePurge, delayedPurge
}

// ListUsers returns all registered users sorted by ID ascending.
func (s *Service) ListUsers() []*User {
	s.mu.RLock()
	defer s.mu.RUnlock()
	out := make([]*User, 0, len(s.users))
	for _, u := range s.users {
		cp := *u
		out = append(out, &cp)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out
}

// GetPrivateAlbumStatus returns whether the user has configured a private album PIN and how many private assets exist.
func (s *Service) GetPrivateAlbumStatus(userID int64) (bool, int, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	u, ok := s.users[userID]
	if !ok {
		return false, 0, ErrNotFound
	}
	cnt := 0
	for _, a := range s.assets {
		if !a.IsDeleted && a.IsPrivate && a.OwnerID == userID {
			cnt++
		}
	}
	return u.PrivatePinHash != "", cnt, nil
}

// SetPrivatePin sets or updates a user's private album password.
func (s *Service) SetPrivatePin(userID int64, oldPin, newPin string) error {
	newPin = strings.TrimSpace(newPin)
	if len(newPin) < 4 || len(newPin) > 64 {
		return fmt.Errorf("%w: password must be 4-64 characters", ErrInvalidInput)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	u, ok := s.users[userID]
	if !ok {
		return ErrNotFound
	}
	if u.PrivatePinHash != "" && !checkPassword(oldPin, u.PrivatePinHash) {
		return ErrPermissionDenied
	}
	hash, err := hashPassword(newPin)
	if err != nil {
		return err
	}
	u.PrivatePinHash = hash
	u.HasPrivatePin = true
	if s.db != nil {
		if _, err := s.db.Exec(`UPDATE users SET private_pin_hash = $1 WHERE id = $2`, hash, u.ID); err != nil {
			return err
		}
	}
	return nil
}

// VerifyPrivatePin checks whether the given password matches the user's private album password.
func (s *Service) VerifyPrivatePin(userID int64, pin string) error {
	s.mu.RLock()
	defer s.mu.RUnlock()
	u, ok := s.users[userID]
	if !ok {
		return ErrNotFound
	}
	if u.PrivatePinHash == "" {
		return fmt.Errorf("%w: private album password not set", ErrInvalidInput)
	}
	if !checkPassword(pin, u.PrivatePinHash) {
		return ErrPermissionDenied
	}
	return nil
}

// ListPrivateAssets returns all non-deleted private assets owned by userID.
func (s *Service) ListPrivateAssets(userID int64) []*MediaAsset {
	s.mu.RLock()
	defer s.mu.RUnlock()
	var out []*MediaAsset
	for _, a := range s.assets {
		if !a.IsDeleted && a.IsPrivate && a.OwnerID == userID {
			cp := *a
			out = append(out, &cp)
		}
	}
	sort.Slice(out, func(i, j int) bool {
		return out[i].ID > out[j].ID
	})
	return out
}

// SetAssetsPrivate moves owned assets into or out of the private album.
func (s *Service) SetAssetsPrivate(actorID int64, assetIDs []int64, isPrivate bool) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	u, ok := s.users[actorID]
	if !ok {
		return 0, ErrNotFound
	}
	if isPrivate && u.PrivatePinHash == "" {
		return 0, fmt.Errorf("%w: set private album password first", ErrInvalidInput)
	}
	updated := 0
	for _, id := range assetIDs {
		a, exists := s.assets[id]
		if !exists || a.IsDeleted || a.OwnerID != actorID {
			continue
		}
		if a.IsPrivate == isPrivate {
			continue
		}
			a.IsPrivate = isPrivate
			updated++
			if isPrivate {
				s.unindexPublicHashLocked(a.OwnerID, a.PrimaryObjectHash)
				for _, shared := range s.groupShares {
					delete(shared, a.ID)
				}
			} else {
				s.indexPublicHashLocked(a.OwnerID, a.PrimaryObjectHash)
			}
		if s.db != nil {
			_, _ = s.db.Exec(`UPDATE media_assets SET is_private = $1 WHERE id = $2`, isPrivate, a.ID)
		}
	}
	return updated, nil
}

// UpdateUserQuota updates a user's storage quota in bytes.
func (s *Service) UpdateUserQuota(userID, quotaBytes int64) (*User, error) {
	if quotaBytes < 0 {
		return nil, ErrInvalidInput
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	u, ok := s.users[userID]
	if !ok {
		return nil, ErrNotFound
	}
	u.QuotaBytes = quotaBytes
	if s.db != nil {
		_, _ = s.db.Exec(`UPDATE users SET quota_bytes = $1 WHERE id = $2`, u.QuotaBytes, u.ID)
	}
	cp := *u
	return &cp, nil
}

// UpdateUserRole updates a user's role ("admin" or "user").
func (s *Service) UpdateUserRole(userID int64, role string) (*User, error) {
	if role != "admin" && role != "user" {
		return nil, ErrInvalidInput
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	u, ok := s.users[userID]
	if !ok {
		return nil, ErrNotFound
	}
	u.Role = role
	if s.db != nil {
		_, _ = s.db.Exec(`UPDATE users SET role = $1 WHERE id = $2`, u.Role, u.ID)
	}
	cp := *u
	return &cp, nil
}

// UpdateUserTier updates a user's membership/service level (e.g. "free", "pro", "vip", "enterprise").
func (s *Service) UpdateUserTier(userID int64, tier string) (*User, error) {
	tier = strings.TrimSpace(strings.ToLower(tier))
	if tier == "" {
		return nil, ErrInvalidInput
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	u, ok := s.users[userID]
	if !ok {
		return nil, ErrNotFound
	}
	u.Tier = tier
	if s.db != nil {
		_, _ = s.db.Exec(`UPDATE users SET tier = $1 WHERE id = $2`, u.Tier, u.ID)
	}
	cp := *u
	return &cp, nil
}

// UpdateUserPinnedStorage binds a user's uploads strictly to a single external storage node (or "" for auto-scheduling).
func (s *Service) UpdateUserPinnedStorage(userID int64, storageID string) (*User, error) {
	storageID = strings.TrimSpace(storageID)
	s.mu.Lock()
	defer s.mu.Unlock()
	u, ok := s.users[userID]
	if !ok {
		return nil, ErrNotFound
	}
	u.PinnedStorageID = storageID
	if s.db != nil {
		_, _ = s.db.Exec(`UPDATE users SET pinned_storage_id = $1 WHERE id = $2`, u.PinnedStorageID, u.ID)
	}
	cp := *u
	return &cp, nil
}

// RecordLoginLocation records the user's login IP, analyzed region, and timestamp.
func (s *Service) RecordLoginLocation(userID int64, ip, region string) (*User, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	u, ok := s.users[userID]
	if !ok {
		return nil, ErrNotFound
	}
	now := time.Now().UTC()
	if ip != "" {
		u.LastLoginIP = ip
	}
	if region != "" {
		u.LastLoginRegion = region
	}
	u.LastLoginAt = &now
	if s.db != nil {
		_, _ = s.db.Exec(`UPDATE users SET last_login_ip = $1, last_login_region = $2, last_login_at = $3 WHERE id = $4`, u.LastLoginIP, u.LastLoginRegion, u.LastLoginAt, u.ID)
	}
	cp := *u
	return &cp, nil
}

// CanAccessAsset returns true if userID owns the asset or is a member of a group the asset is shared to.
func (s *Service) CanAccessAsset(userID, assetID int64) bool {
	s.mu.RLock()
	defer s.mu.RUnlock()
	a, ok := s.assets[assetID]
	if !ok || a.IsDeleted {
		return false
	}
	if a.IsPrivate {
		return a.OwnerID == userID
	}
	if a.OwnerID == userID {
		return true
	}
	for gid, shared := range s.groupShares {
		if shared[assetID] {
			if members, ok := s.members[gid]; ok {
				if _, isMember := members[userID]; isMember {
					return true
				}
			}
		}
	}
	return false
}

func inferMediaFormat(mimeType, filename string) string {
	ext := strings.TrimPrefix(strings.ToUpper(filepath.Ext(filename)), ".")
	if ext != "" {
		if ext == "JPG" {
			return "JPEG"
		}
		return ext
	}
	mt := strings.ToLower(mimeType)
	switch {
	case strings.Contains(mt, "jpeg"):
		return "JPEG"
	case strings.Contains(mt, "heic"):
		return "HEIC"
	case strings.Contains(mt, "heif"):
		return "HEIF"
	case strings.Contains(mt, "png"):
		return "PNG"
	case strings.Contains(mt, "webp"):
		return "WEBP"
	case strings.Contains(mt, "gif"):
		return "GIF"
	case strings.Contains(mt, "quicktime"):
		return "MOV"
	case strings.Contains(mt, "mp4"):
		return "MP4"
	default:
		return "RAW"
	}
}

func containsToken(text string, tokens []string) bool {
	isAlphaNum := func(b byte) bool {
		return (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9')
	}
	for _, tok := range tokens {
		start := 0
		for {
			idx := strings.Index(text[start:], tok)
			if idx < 0 {
				break
			}
			pos := start + idx
			end := pos + len(tok)
			leftOK := pos == 0 || !isAlphaNum(text[pos-1])
			rightOK := end == len(text) || !isAlphaNum(text[end])
			if leftOK && rightOK {
				return true
			}
			start = pos + 1
		}
	}
	return false
}

func exifHasPerson(exifJSON string) bool {
	if strings.TrimSpace(exifJSON) == "" {
		return false
	}
	compact := strings.ReplaceAll(strings.ToLower(exifJSON), " ", "")
	if strings.Contains(compact, `"has_person":true`) {
		return true
	}
	if strings.Contains(compact, `"face_count":`) &&
		!strings.Contains(compact, `"face_count":0,`) &&
		!strings.Contains(compact, `"face_count":0}`) {
		return true
	}
	return false
}

func classifySmartAlbumGroup(req CommitRequest) string {
	g := strings.ToLower(strings.TrimSpace(req.AlbumGroup))
	switch g {
	case AlbumGroupCamera, AlbumGroupVideo, AlbumGroupScreenshot, AlbumGroupPeople, AlbumGroupLocation, AlbumGroupDocument, AlbumGroupIDCard, AlbumGroupSelfie:
		return g
	}
	lowerName := strings.ToLower(req.OriginalFilename)
	lowerExif := strings.ToLower(req.ExifJSON)
	if req.IsScreenshot || req.AssetCategory == CategoryScreenshot || strings.Contains(lowerName, "screenshot") {
		return AlbumGroupScreenshot
	}
	if req.MediaType == MediaVideo {
		return AlbumGroupVideo
	}
	for _, kw := range []string{"idcard", "id_card", "id-card", "passport", "license", "bankcard", "bank_card", "credit_card", "certificate", "身份证", "护照", "驾驶证", "行驶证", "社保卡", "银行卡", "营业执照", "户口本", "卡证", "证件", "名片"} {
		if strings.Contains(lowerName, kw) {
			return AlbumGroupIDCard
		}
	}
	if containsToken(lowerName, []string{"cert", "id"}) {
		return AlbumGroupIDCard
	}
	for _, kw := range []string{"document", "camscanner", "scanner", "receipt", "invoice", "contract", "whiteboard", "文档", "扫描", "全能扫描王", "发票", "合同", "票据", "白板", "笔记", "资料", "试卷", "表格"} {
		if strings.Contains(lowerName, kw) {
			return AlbumGroupDocument
		}
	}
	if containsToken(lowerName, []string{"doc", "docs", "scan", "pdf", "ppt", "slide", "note", "notes"}) {
		return AlbumGroupDocument
	}
	for _, kw := range []string{"selfie", "front", "自拍"} {
		if strings.Contains(lowerName, kw) || strings.Contains(lowerExif, kw) {
			return AlbumGroupSelfie
		}
	}
	for _, kw := range []string{"people", "portrait", "face", "person", "人像", "人物"} {
		if strings.Contains(lowerName, kw) || strings.Contains(lowerExif, kw) {
			return AlbumGroupPeople
		}
	}
	if exifHasPerson(req.ExifJSON) {
		return AlbumGroupPeople
	}
	return AlbumGroupCamera
}

// assetBelongsToCategory checks whether an asset falls under one of MyPhoto's 8 album categories.
func assetBelongsToCategory(a *MediaAsset, category string) bool {
	cat := strings.ToLower(strings.TrimSpace(category))
	group := strings.ToLower(strings.TrimSpace(a.AlbumGroup))
	switch cat {
	case AlbumGroupCamera:
		return a.MediaType != MediaVideo && !a.IsScreenshot && (group == "" || group == AlbumGroupCamera)
	case AlbumGroupVideo:
		return a.MediaType == MediaVideo || group == AlbumGroupVideo
	case AlbumGroupScreenshot:
		return a.IsScreenshot || a.AssetCategory == CategoryScreenshot || group == AlbumGroupScreenshot
	case AlbumGroupPeople:
		return group == AlbumGroupPeople || group == AlbumGroupSelfie || exifHasPerson(a.ExifJSON)
	case AlbumGroupLocation:
		return (a.Latitude != nil && a.Longitude != nil) || strings.TrimSpace(a.Location) != "" || group == AlbumGroupLocation
	case AlbumGroupDocument:
		return group == AlbumGroupDocument
	case AlbumGroupIDCard:
		return group == AlbumGroupIDCard
	case AlbumGroupSelfie:
		return group == AlbumGroupSelfie
	default:
		return false
	}
}

// GetAlbumCategories returns summary counts & cover assets for MyPhoto's 8 category albums.
func (s *Service) GetAlbumCategories(userID int64) []AlbumCategorySummary {
	s.mu.RLock()
	defer s.mu.RUnlock()

	defs := []struct {
		key   string
		title string
	}{
		{AlbumGroupCamera, "相机"},
		{AlbumGroupVideo, "视频"},
		{AlbumGroupScreenshot, "截图"},
		{AlbumGroupPeople, "人物"},
		{AlbumGroupLocation, "地点"},
		{AlbumGroupDocument, "文档"},
		{AlbumGroupIDCard, "卡证"},
		{AlbumGroupSelfie, "自拍"},
	}
	summaries := make([]AlbumCategorySummary, len(defs))
	for i, d := range defs {
		summaries[i] = AlbumCategorySummary{Key: d.key, Title: d.title}
	}

	for id := s.nextAssetID - 1; id >= 1; id-- {
		a, ok := s.assets[id]
		if !ok || a.IsDeleted || a.IsPrivate || a.OwnerID != userID {
			continue
		}
		for i := range summaries {
			if assetBelongsToCategory(a, summaries[i].Key) {
				summaries[i].Count++
				if summaries[i].CoverAssetID == 0 {
					summaries[i].CoverAssetID = a.ID
				}
			}
		}
	}
	return summaries
}
