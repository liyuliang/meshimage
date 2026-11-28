package scheduler

import (
	"testing"

	"github.com/liyuliang/meshimage/server/internal/control/node"
)

func TestSelectTargets_RespectsMaxUsageAndCrossRegion(t *testing.T) {
	const gb = 1024 * 1024 * 1024
	nodes := []node.Node{
		{
			ID:         "n-full",
			RoleMode:   node.RoleHybrid,
			Region:     "cn-east",
			Status:     node.StatusActive,
			DiskType:   node.DiskSSD,
			TotalBytes: 100 * gb,
			UsedBytes:  86 * gb, // > 85% cap
			FreeBytes:  14 * gb,
			MaxBWMbps:  1000,
		},
		{
			ID:         "n-east",
			RoleMode:   node.RoleStorageOnly,
			Region:     "cn-east",
			Status:     node.StatusActive,
			DiskType:   node.DiskHDD,
			TotalBytes: 1000 * gb,
			UsedBytes:  200 * gb,
			FreeBytes:  800 * gb,
			MaxBWMbps:  500,
		},
		{
			ID:         "n-south",
			RoleMode:   node.RoleStorageOnly,
			Region:     "cn-south",
			Status:     node.StatusActive,
			DiskType:   node.DiskSSD,
			TotalBytes: 500 * gb,
			UsedBytes:  100 * gb,
			FreeBytes:  400 * gb,
			MaxBWMbps:  1000,
		},
		{
			ID:         "n-cache-only",
			RoleMode:   node.RoleCacheOnly,
			Region:     "cn-north",
			Status:     node.StatusActive,
			DiskType:   node.DiskNVMe,
			TotalBytes: 30 * gb,
			FreeBytes:  20 * gb,
		},
	}

	targets, err := SelectTargets(nodes, Config{DefaultMaxUsagePct: 85, MinFreeBytes: 5 * gb}, PlacementRequest{
		ObjectSizeBytes: 10 * 1024 * 1024,
		PreferredRegion: "cn-east",
		TargetReplicas:  2,
	})
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if len(targets) != 2 {
		t.Fatalf("expected 2 targets, got %d", len(targets))
	}
	if targets[0].ID != "n-east" || targets[1].ID != "n-south" {
		t.Fatalf("unexpected targets: %+v", targets)
	}

	_, decisions, err := SelectTargetsWithReport(nodes, Config{DefaultMaxUsagePct: 85, MinFreeBytes: 5 * gb}, PlacementRequest{
		ObjectSizeBytes: 10 * 1024 * 1024,
		PreferredRegion: "cn-east",
		TargetReplicas:  2,
	})
	if err != nil {
		t.Fatalf("SelectTargetsWithReport error: %v", err)
	}
	if len(decisions) != len(nodes) {
		t.Fatalf("expected %d node decisions, got %d", len(nodes), len(decisions))
	}
}

func TestComputeWeight_HotDiskIOWaitAndBandwidth(t *testing.T) {
	const gb = 1024 * 1024 * 1024
	nvme := node.Node{ID: "nvme", DiskType: node.DiskNVMe, TotalBytes: 100 * gb, FreeBytes: 100 * gb, MaxBWMbps: 1000}
	ssd := node.Node{ID: "ssd", DiskType: node.DiskSSD, TotalBytes: 100 * gb, FreeBytes: 100 * gb, MaxBWMbps: 1000}
	hdd := node.Node{ID: "hdd", DiskType: node.DiskHDD, TotalBytes: 100 * gb, FreeBytes: 100 * gb, MaxBWMbps: 1000}

	wNVMe := ComputeWeight(nvme, true)
	wSSD := ComputeWeight(ssd, true)
	wHDD := ComputeWeight(hdd, true)
	if !(wNVMe > wSSD && wSSD > wHDD) {
		t.Fatalf("expected hot disk order NVMe > SSD > HDD, got %.2f / %.2f / %.2f", wNVMe, wSSD, wHDD)
	}

	// High IOWait (>20%) and high bandwidth saturation (95%) must significantly penalize score.
	busyNVMe := nvme
	busyNVMe.IOWaitPct = 35
	busyNVMe.CurrentBWMbps = 950
	wBusy := ComputeWeight(busyNVMe, true)
	if wBusy >= wNVMe*0.2 {
		t.Fatalf("expected severe penalty for busy node, got normal=%.2f busy=%.2f", wNVMe, wBusy)
	}
}
