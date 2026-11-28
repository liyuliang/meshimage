package driver

import (
	"context"
	"errors"
	"io"
	"time"
)

// ErrUnsupported is returned when a driver does not support an operation (e.g. local disk Archive restore).
var ErrUnsupported = errors.New("operation unsupported by storage driver")

// ErrNotFound is returned when an object does not exist on the backend.
var ErrNotFound = errors.New("object not found")

// StorageTier represents the lifecycle tier of an object.
type StorageTier string

const (
	TierHotSSD      StorageTier = "HOT_SSD"
	TierStandard    StorageTier = "STANDARD"
	TierIA          StorageTier = "IA"
	TierArchive     StorageTier = "ARCHIVE"
	TierColdArchive StorageTier = "COLD_ARCHIVE"
	TierDeepArchive StorageTier = "DEEP_ARCHIVE"
)

// RestoreStatus represents the archive restore state of an object.
type RestoreStatus string

const (
	RestoreNone      RestoreStatus = "NONE"
	RestoreRestoring RestoreStatus = "RESTORING"
	RestoreRestored  RestoreStatus = "RESTORED"
)

// RestoreSpeed controls retrieval priority for archived objects.
type RestoreSpeed string

const (
	RestoreSpeedStandard  RestoreSpeed = "Standard"
	RestoreSpeedExpedited RestoreSpeed = "Expedited"
)

// ByteRange specifies an optional partial read range.
type ByteRange struct {
	Offset int64
	Length int64
}

// ObjectMeta holds object metadata returned or passed to a driver.
type ObjectMeta struct {
	Key         string
	SizeBytes   int64
	ContentType string
	ETag        string
	Tier        StorageTier
}

// NodeMetrics holds health and capacity metrics reported by ProbeHealth.
type NodeMetrics struct {
	Healthy       bool
	LatencyMs     int64
	TotalBytes    int64
	UsedBytes     int64
	FreeBytes     int64
	CurrentBWMbps int
	IOWaitPct     float64
}

// RestoreInfo describes the current archive restore status of an object.
type RestoreInfo struct {
	Status    RestoreStatus
	ExpiresAt *time.Time
}

// StorageDriver abstracts physical storage nodes (MeshAgent) and cloud object storage (OSS / S3).
type StorageDriver interface {
	Type() string
	Put(ctx context.Context, key string, r io.Reader, size int64, meta ObjectMeta) error
	Get(ctx context.Context, key string, rangeOpt *ByteRange) (io.ReadCloser, ObjectMeta, error)
	Stat(ctx context.Context, key string) (ObjectMeta, error)
	Delete(ctx context.Context, key string) error
	PresignPut(ctx context.Context, key string, contentType string, ttl time.Duration) (string, error)
	PresignGet(ctx context.Context, key string, ttl time.Duration) (string, error)
	ProbeHealth(ctx context.Context) (NodeMetrics, error)

	ChangeStorageClass(ctx context.Context, key string, targetClass StorageTier) error
	RestoreObject(ctx context.Context, key string, days int, speed RestoreSpeed) error
	GetRestoreStatus(ctx context.Context, key string) (RestoreInfo, error)
}
