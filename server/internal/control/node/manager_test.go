package node

import (
	"errors"
	"testing"
	"time"
)

func TestManager_RegisterHeartbeatStaleAndRemove(t *testing.T) {
	mgr := NewManager()

	mgr.Register(Node{
		ID:         "storage-1",
		RoleMode:   RoleStorageOnly,
		Region:     "cn-east",
		DiskType:   DiskHDD,
		TotalBytes: 1000,
		FreeBytes:  900,
	})
	mgr.Register(Node{
		ID:       "cache-1",
		RoleMode: RoleCacheOnly,
		Region:   "cn-east",
	})

	// Cache-only node can be removed directly.
	if err := mgr.Remove("cache-1"); err != nil {
		t.Fatalf("expected cache-only node removal to succeed, got %v", err)
	}

	// Active storage node cannot be removed before decommission.
	if err := mgr.Remove("storage-1"); !errors.Is(err, ErrCannotRemoveNode) {
		t.Fatalf("expected ErrCannotRemoveNode, got %v", err)
	}

	// Simulate stale heartbeat -> marked OFFLINE, then recovered by Heartbeat.
	mgr.mu.Lock()
	n := mgr.nodes["storage-1"]
	n.LastHeartbeat = time.Now().UTC().Add(-2 * time.Minute)
	mgr.nodes["storage-1"] = n
	mgr.mu.Unlock()

	stale := mgr.MarkStaleOffline(1 * time.Minute)
	if len(stale) != 1 || stale[0] != "storage-1" {
		t.Fatalf("expected storage-1 to be marked offline, got %v", stale)
	}

	updated, err := mgr.Heartbeat("storage-1", HeartbeatPayload{UsedBytes: 200, FreeBytes: 800})
	if err != nil || updated.Status != StatusActive {
		t.Fatalf("expected heartbeat to recover node to ACTIVE, got %+v err=%v", updated, err)
	}

	_, _ = mgr.SetStatus("storage-1", StatusDecommissioned)
	if err := mgr.Remove("storage-1"); err != nil {
		t.Fatalf("expected decommissioned node removal to succeed, got %v", err)
	}
}

func TestNode_CanAcceptWriteThreshold(t *testing.T) {
	n := Node{
		ID:         "n1",
		RoleMode:   RoleHybrid,
		Status:     StatusActive,
		TotalBytes: 1000,
		UsedBytes:  800,
		FreeBytes:  200,
	}
	if !n.CanAcceptWrite(50, 85, 100) {
		t.Fatalf("expected 85%% boundary write to succeed")
	}
	if n.CanAcceptWrite(60, 85, 100) {
		t.Fatalf("expected write exceeding 85%% cap to be rejected")
	}
	n.MaxUsagePct = 90
	if !n.CanAcceptWrite(60, 85, 100) {
		t.Fatalf("expected node-level 90%% override to allow write")
	}
}
