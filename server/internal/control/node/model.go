package node

import "time"

// RoleMode defines whether a node acts as persistent storage, cache, or both.
type RoleMode string

const (
	RoleStorageOnly RoleMode = "STORAGE_ONLY"
	RoleCacheOnly   RoleMode = "CACHE_ONLY"
	RoleHybrid      RoleMode = "HYBRID"
)

// Status represents the lifecycle state of a node.
type Status string

const (
	StatusJoining        Status = "JOINING"
	StatusActive         Status = "ACTIVE"
	StatusEvaluating     Status = "EVALUATING"
	StatusDraining       Status = "DRAINING"
	StatusMigrating      Status = "MIGRATING"
	StatusDecommissioned Status = "DECOMMISSIONED"
	StatusOffline        Status = "OFFLINE"
)

// DiskType classifies the underlying storage medium.
type DiskType string

const (
	DiskNVMe        DiskType = "NVME"
	DiskSSD         DiskType = "SSD"
	DiskHDD         DiskType = "HDD"
	DiskCloudObject DiskType = "CLOUD_OBJECT"
)

// Node represents a heterogeneous storage and/or cache node in MeshImage.
type Node struct {
	ID              string
	Name            string
	RoleMode        RoleMode
	DriverType      string
	Region          string
	Zone            string
	Endpoint        string
	Status          Status
	DiskType        DiskType
	TotalBytes      int64
	UsedBytes       int64
	FreeBytes       int64
	CacheQuotaBytes int64
	CacheUsedBytes  int64
	MaxUsagePct     int // 0 means inherit global default (85%)
	MaxBWMbps       int
	CurrentBWMbps   int
	IOWaitPct       float64
	WeightScore     float64
	LastHeartbeat   time.Time
}

// EffectiveMaxUsagePct returns the node's disk usage cap, falling back to defaultPct (e.g. 85).
func (n Node) EffectiveMaxUsagePct(defaultPct int) int {
	if n.MaxUsagePct > 0 && n.MaxUsagePct <= 100 {
		return n.MaxUsagePct
	}
	return defaultPct
}

// SupportsStorage reports whether the node holds persistent data.
func (n Node) SupportsStorage() bool {
	return n.RoleMode == RoleStorageOnly || n.RoleMode == RoleHybrid
}

// CanAcceptWrite checks whether the node is eligible for new persistent object placement.
func (n Node) CanAcceptWrite(objectSize int64, defaultMaxUsagePct int, minFreeBytes int64) bool {
	if n.Status != StatusActive || !n.SupportsStorage() || n.TotalBytes <= 0 {
		return false
	}
	projectedUsed := n.UsedBytes + objectSize
	projectedFree := n.FreeBytes - objectSize
	if projectedFree < minFreeBytes {
		return false
	}
	usagePct := float64(projectedUsed) * 100.0 / float64(n.TotalBytes)
	return usagePct <= float64(n.EffectiveMaxUsagePct(defaultMaxUsagePct))
}
