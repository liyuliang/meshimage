package album

import "time"

// MediaType classifies the stored media asset.
type MediaType string

const (
	MediaPhoto     MediaType = "photo"
	MediaLivePhoto MediaType = "live_photo"
	MediaAnimated  MediaType = "animated"
	MediaVideo     MediaType = "video"
	MediaRaw       MediaType = "raw"
)

// AssetCategory classifies how the asset was created.
type AssetCategory string

const (
	CategoryCamera     AssetCategory = "camera"
	CategoryScreenshot AssetCategory = "screenshot"
	CategorySavedImage AssetCategory = "saved_image"
)

// SmartAlbumGroup defines MyPhoto application-layer album categories.
const (
	AlbumGroupCamera     = "camera"
	AlbumGroupVideo      = "video"
	AlbumGroupScreenshot = "screenshot"
	AlbumGroupPeople     = "people"
	AlbumGroupLocation   = "location"
	AlbumGroupDocument   = "document"
	AlbumGroupIDCard     = "idcard"
	AlbumGroupSelfie     = "selfie"
)

// GroupRole defines a member's permission level inside a shared group.
type GroupRole string

const (
	RoleOwner  GroupRole = "OWNER"
	RoleAdmin  GroupRole = "ADMIN"
	RoleMember GroupRole = "MEMBER"
	RoleViewer GroupRole = "VIEWER"
)

// User represents an album application user.
type User struct {
	ID              int64      `json:"id"`
	Username        string     `json:"username"`
	PasswordHash    string     `json:"-"`
	PrivatePinHash  string     `json:"-"`
	HasPrivatePin   bool       `json:"has_private_pin"`
	OIDCSub         string     `json:"oidc_sub,omitempty"`
	Email           string     `json:"email,omitempty"`
	AvatarURL       string     `json:"avatar_url,omitempty"`
	Role            string     `json:"role,omitempty"`
	Tier            string     `json:"tier,omitempty"`
	PinnedStorageID string     `json:"pinned_storage_id,omitempty"`
	LastLoginIP     string     `json:"last_login_ip,omitempty"`
	LastLoginRegion string     `json:"last_login_region,omitempty"`
	LastLoginAt     *time.Time `json:"last_login_at,omitempty"`
	QuotaBytes      int64      `json:"quota_bytes"`
	UsedBytes       int64      `json:"used_bytes"`
	CreatedAt       time.Time  `json:"created_at"`
}

// Group represents a shared photo album group (e.g. family album).
type Group struct {
	ID         int64     `json:"id"`
	Name       string    `json:"name"`
	CreatorID  int64     `json:"creator_id"`
	InviteCode string    `json:"invite_code"`
	CreatedAt  time.Time `json:"created_at"`
}

// GroupMember tracks membership and archive-restore permissions in a group.
type GroupMember struct {
	GroupID    int64     `json:"group_id"`
	UserID     int64     `json:"user_id"`
	Role       GroupRole `json:"role"`
	CanRestore bool      `json:"can_restore"`
	JoinedAt   time.Time `json:"joined_at"`
}

// MediaAsset is the application-level abstraction over raw content-addressed objects.
type MediaAsset struct {
	ID                int64         `json:"id"`
	OwnerID           int64         `json:"owner_id"`
	DeviceID          string        `json:"device_id,omitempty"`
	MediaType         MediaType     `json:"media_type"`
	AssetCategory     AssetCategory `json:"asset_category"`
	MimeType          string        `json:"mime_type"`
	OriginalFilename  string        `json:"original_filename"`
	IsAnimated        bool          `json:"is_animated"`
	IsScreenshot      bool          `json:"is_screenshot"`
	IsPrivate         bool          `json:"is_private,omitempty"`
	PrimaryObjectHash string        `json:"primary_object_hash"`
	PairedVideoHash   string        `json:"paired_video_hash,omitempty"`
	ThumbSMHash       string        `json:"thumb_sm_hash,omitempty"`
	ThumbMDHash       string        `json:"thumb_md_hash,omitempty"`
	AccessPath        string        `json:"access_path"`
	ThumbSMPath       string        `json:"thumb_sm_path"`
	ThumbMDPath       string        `json:"thumb_md_path"`
	PairedVideoPath   string        `json:"paired_video_path,omitempty"`
	SizeBytes         int64         `json:"size_bytes"`
	Width             int           `json:"width,omitempty"`
	Height            int           `json:"height,omitempty"`
	DurationMs        int           `json:"duration_ms,omitempty"`
	PHash             uint64        `json:"phash,omitempty"`
	Format            string        `json:"format,omitempty"`
	Location          string        `json:"location,omitempty"`
	Latitude          *float64      `json:"latitude,omitempty"`
	Longitude         *float64      `json:"longitude,omitempty"`
	ExifJSON          string        `json:"exif_json,omitempty"`
	AlbumGroup        string        `json:"album_group,omitempty"`
	StorageTier       string        `json:"storage_tier"`
	RestoreStatus     string        `json:"restore_status"`
	CapturedAt        *time.Time    `json:"captured_at,omitempty"`
	UploadedAt        time.Time     `json:"uploaded_at"`
	ArchiveAfterAt    time.Time     `json:"archive_after_at"`
	IsDeleted         bool          `json:"is_deleted"`
	DeletedAt         *time.Time    `json:"deleted_at,omitempty"`
	PurgeAfterAt      *time.Time    `json:"purge_after_at,omitempty"`
}

// SimilarGroup clusters visually similar photos or videos based on pHash and timestamp/duration.
type SimilarGroup struct {
	RecommendedKeepID int64        `json:"recommended_keep_id"`
	Assets            []MediaAsset `json:"assets"`
}

// AlbumCategorySummary summarizes an upper-layer MyPhoto smart album bucket.
type AlbumCategorySummary struct {
	Key          string `json:"key"`
	Title        string `json:"title"`
	Count        int    `json:"count"`
	CoverAssetID int64  `json:"cover_asset_id,omitempty"`
}
