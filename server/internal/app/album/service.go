package album

import (
	"errors"
	"fmt"
	"math/bits"
	"sync"
	"time"
)

var (
	ErrNotFound          = errors.New("resource not found")
	ErrPermissionDenied  = errors.New("permission denied")
	ErrAlreadyExists     = errors.New("already exists")
	ErrInvalidInput      = errors.New("invalid input")
	ErrQuotaExceeded     = errors.New("user storage quota exceeded")
	DefaultArchiveDays   = 180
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
	CapturedAt        *time.Time    `json:"captured_at"`
}

// Service implements album backup, group sharing, similarity clustering, and archive lifecycle logic.
type Service struct {
	mu          sync.RWMutex
	nextUserID  int64
	nextGroupID int64
	nextAssetID int64

	users       map[int64]*User
	groups      map[int64]*Group
	members     map[int64]map[int64]*GroupMember // groupID -> userID -> member
	assets      map[int64]*MediaAsset
	hashIndex   map[string]bool                  // known primary object hashes for batch-check
	groupShares map[int64]map[int64]bool         // groupID -> assetID -> shared
}

// NewService creates an in-memory album application service.
func NewService() *Service {
	return &Service{
		nextUserID:  1,
		nextGroupID: 1,
		nextAssetID: 1,
		users:       make(map[int64]*User),
		groups:      make(map[int64]*Group),
		members:     make(map[int64]map[int64]*GroupMember),
		assets:      make(map[int64]*MediaAsset),
		hashIndex:   make(map[string]bool),
		groupShares: make(map[int64]map[int64]bool),
	}
}

// CreateUser registers a new album user.
func (s *Service) CreateUser(username string, quotaBytes int64) (*User, error) {
	if username == "" {
		return nil, ErrInvalidInput
	}
	if quotaBytes <= 0 {
		quotaBytes = 100 * 1024 * 1024 * 1024
	}
	s.mu.Lock()
	defer s.mu.Unlock()

	for _, u := range s.users {
		if u.Username == username {
			return nil, ErrAlreadyExists
		}
	}
	u := &User{
		ID:         s.nextUserID,
		Username:   username,
		QuotaBytes: quotaBytes,
		CreatedAt:  time.Now().UTC(),
	}
	s.nextUserID++
	s.users[u.ID] = u
	return u, nil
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

// CommitAsset records a new media asset with abstract access paths and 6-month archive schedule.
func (s *Service) CommitAsset(req CommitRequest) (*MediaAsset, error) {
	if req.OwnerID <= 0 || req.PrimaryObjectHash == "" {
		return nil, ErrInvalidInput
	}
	s.mu.Lock()
	defer s.mu.Unlock()

	u, ok := s.users[req.OwnerID]
	if !ok {
		return nil, ErrNotFound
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
	u.UsedBytes += req.SizeBytes
	return asset, nil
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
		if !ok || a.IsDeleted || a.OwnerID != actorID {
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
		if !ok || a.IsDeleted {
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
		if !ok || a.IsDeleted || a.OwnerID != userID || a.PHash == 0 {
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
		}

		if a.StorageTier == "STANDARD" {
			a.PurgeAfterAt = &t
			immediatePurge = append(immediatePurge, aid)
			continue
		}

		minHoldEnd := a.ArchiveAfterAt.Add(time.Duration(ArchiveMinHoldDays) * 24 * time.Hour)
		if !now.Before(minHoldEnd) {
			a.PurgeAfterAt = &t
			immediatePurge = append(immediatePurge, aid)
		} else {
			a.PurgeAfterAt = &minHoldEnd
			delayedPurge = append(delayedPurge, aid)
		}
	}
	return immediatePurge, delayedPurge
}
