package migrator

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http/httptest"
	"testing"

	"github.com/liyuliang/meshimage/server/agent"
	"github.com/liyuliang/meshimage/server/internal/control/node"
	"github.com/liyuliang/meshimage/server/internal/control/scheduler"
	"github.com/liyuliang/meshimage/server/internal/driver"
	"github.com/liyuliang/meshimage/server/internal/driver/localcache"
)

func startTestAgent(t *testing.T) *httptest.Server {
	t.Helper()
	drv, err := localcache.New(t.TempDir(), 100*1024*1024)
	if err != nil {
		t.Fatalf("init localcache: %v", err)
	}
	srv := httptest.NewServer(agent.NewServer(drv))
	t.Cleanup(srv.Close)
	return srv
}

func TestEndToEnd_PutGetEvaluateMigrateAndRemove(t *testing.T) {
	a1 := startTestAgent(t)
	a2 := startTestAgent(t)
	a3 := startTestAgent(t)

	mgr := node.NewManager()
	mgr.Register(node.Node{
		ID:         "node-east",
		RoleMode:   node.RoleHybrid,
		Region:     "cn-east",
		Endpoint:   a1.URL,
		DiskType:   node.DiskSSD,
		TotalBytes: 1000,
		FreeBytes:  900,
		MaxBWMbps:  1000,
	})
	mgr.Register(node.Node{
		ID:         "node-south",
		RoleMode:   node.RoleStorageOnly,
		Region:     "cn-south",
		Endpoint:   a2.URL,
		DiskType:   node.DiskHDD,
		TotalBytes: 1000,
		FreeBytes:  900,
		MaxBWMbps:  500,
	})
	mgr.Register(node.Node{
		ID:         "node-west",
		RoleMode:   node.RoleStorageOnly,
		Region:     "cn-west",
		Endpoint:   a3.URL,
		DiskType:   node.DiskSSD,
		TotalBytes: 1000,
		UsedBytes:  840, // Near 85% cap: only 10 bytes left -> blocks migration initially
		FreeBytes:  160,
		MaxBWMbps:  500,
	})

	svc := NewService(mgr, scheduler.Config{DefaultMaxUsagePct: 85, MinFreeBytes: 0})
	ctx := context.Background()

	payload := []byte("meshimage-photo-binary-payload-1234567890")
	rec, err := svc.PutObject(ctx, bytes.NewReader(payload), "image/jpeg", "cn-east", 2)
	if err != nil {
		t.Fatalf("PutObject failed: %v", err)
	}
	if len(rec.NodeIDs) != 2 {
		t.Fatalf("expected 2 replicas, got %d", len(rec.NodeIDs))
	}

	// 1. Removal before decommission must fail.
	if err := mgr.Remove("node-east"); !errors.Is(err, node.ErrCannotRemoveNode) {
		t.Fatalf("expected ErrCannotRemoveNode, got %v", err)
	}

	// 2. Decommission node-east when node-west is near capacity -> must be BLOCKED.
	rep, err := svc.DecommissionNode(ctx, "node-east")
	if !errors.Is(err, ErrDecommissionBlocked) || rep.Passed {
		t.Fatalf("expected ErrDecommissionBlocked, got err=%v passed=%v", err, rep.Passed)
	}

	// 3. Free up capacity on node-west via heartbeat -> evaluation passes & migrates.
	_, err = mgr.Heartbeat("node-west", node.HeartbeatPayload{UsedBytes: 100, FreeBytes: 900})
	if err != nil {
		t.Fatalf("Heartbeat failed: %v", err)
	}

	rep, err = svc.DecommissionNode(ctx, "node-east")
	if err != nil || !rep.Passed {
		t.Fatalf("expected decommission to pass and migrate, got err=%v rep=%+v", err, rep)
	}
	if rec.NodeIDs["node-east"] {
		t.Fatalf("expected node-east to be removed from object replicas")
	}

	// 4. Safe removal now succeeds.
	if err := mgr.Remove("node-east"); err != nil {
		t.Fatalf("Remove after decommission failed: %v", err)
	}

	// 5. Object remains readable from remaining replicas.
	rc, _, err := svc.GetObject(ctx, rec.Hash, "cn-west")
	if err != nil {
		t.Fatalf("GetObject after migration failed: %v", err)
	}
	defer rc.Close()
	got, _ := io.ReadAll(rc)
	if !bytes.Equal(got, payload) {
		t.Fatalf("migrated payload mismatch: got %q want %q", got, payload)
	}
}

func TestService_PutDedupAndGetObjectFailover(t *testing.T) {
	aEast := startTestAgent(t)
	aSouth := startTestAgent(t)

	mgr := node.NewManager()
	mgr.Register(node.Node{
		ID: "n-east", RoleMode: node.RoleStorageOnly, Region: "cn-east", Endpoint: aEast.URL,
		DiskType: node.DiskSSD, TotalBytes: 10000, FreeBytes: 9000, MaxBWMbps: 500,
	})
	mgr.Register(node.Node{
		ID: "n-south", RoleMode: node.RoleStorageOnly, Region: "cn-south", Endpoint: aSouth.URL,
		DiskType: node.DiskSSD, TotalBytes: 10000, FreeBytes: 9000, MaxBWMbps: 500,
	})

	svc := NewService(mgr, scheduler.Config{DefaultMaxUsagePct: 85, MinFreeBytes: 0})
	ctx := context.Background()

	payload := []byte("dedup-and-failover-payload-001")
	rec1, err := svc.PutObject(ctx, bytes.NewReader(payload), "image/png", "cn-east", 2)
	if err != nil {
		t.Fatalf("first PutObject failed: %v", err)
	}
	// Duplicate PutObject must return the exact same record without error.
	rec2, err := svc.PutObject(ctx, bytes.NewReader(payload), "image/png", "cn-south", 2)
	if err != nil || rec2.Hash != rec1.Hash {
		t.Fatalf("expected dedup hit, got rec2=%+v err=%v", rec2, err)
	}

	// Simulate primary preferred region node (n-east) going down without notifying control plane.
	aEast.Close()

	// GetObject with preferredRegion=cn-east must seamlessly failover to n-south.
	rc, _, err := svc.GetObject(ctx, rec1.Hash, "cn-east")
	if err != nil {
		t.Fatalf("GetObject failover failed: %v", err)
	}
	got, _ := io.ReadAll(rc)
	_ = rc.Close()
	if !bytes.Equal(got, payload) {
		t.Fatalf("failover payload mismatch: got %q want %q", got, payload)
	}
}

func TestService_ReconcileReplicasAfterCrashAndNewNode(t *testing.T) {
	a1 := startTestAgent(t)
	a2 := startTestAgent(t)
	a3 := startTestAgent(t)

	mgr := node.NewManager()
	mgr.Register(node.Node{
		ID: "n1", RoleMode: node.RoleStorageOnly, Region: "cn-north", Endpoint: a1.URL,
		DiskType: node.DiskSSD, TotalBytes: 5000, FreeBytes: 5000, MaxBWMbps: 500,
	})
	mgr.Register(node.Node{
		ID: "n2", RoleMode: node.RoleStorageOnly, Region: "ap-east", Endpoint: a2.URL,
		DiskType: node.DiskNVMe, TotalBytes: 6000, FreeBytes: 6000, MaxBWMbps: 1000,
	})

	svc := NewService(mgr, scheduler.Config{DefaultMaxUsagePct: 85, MinFreeBytes: 0})
	ctx := context.Background()

	payload := []byte("auto-heal-after-node-crash-001")
	rec, err := svc.PutObject(ctx, bytes.NewReader(payload), "image/png", "cn-north", 2)
	if err != nil {
		t.Fatalf("PutObject failed: %v", err)
	}

	// Simulate n1 sudden crash: stop agent & mark OFFLINE.
	a1.Close()
	_, _ = mgr.SetStatus("n1", node.StatusOffline)

	// Failover read from n2 must still succeed.
	rc, _, err := svc.GetObject(ctx, rec.Hash, "cn-north")
	if err != nil {
		t.Fatalf("failover GetObject failed: %v", err)
	}
	got, _ := io.ReadAll(rc)
	_ = rc.Close()
	if !bytes.Equal(got, payload) {
		t.Fatalf("failover payload mismatch")
	}

	// Add new node n3 (7GB) and run ReconcileReplicas -> should restore 2nd healthy replica onto n3.
	mgr.Register(node.Node{
		ID: "n3", RoleMode: node.RoleStorageOnly, Region: "cn-east", Endpoint: a3.URL,
		DiskType: node.DiskNVMe, TotalBytes: 7000, FreeBytes: 7000, MaxBWMbps: 1000,
	})
	res, err := svc.ReconcileReplicas(ctx)
	if err != nil || res.HealedReplicas != 1 {
		t.Fatalf("expected 1 healed replica, got res=%+v err=%v", res, err)
	}
	if !rec.NodeIDs["n3"] {
		t.Fatalf("expected n3 to receive healed replica, got NodeIDs=%+v", rec.NodeIDs)
	}

	// Simulate n1 coming back online (now 3 active replicas > target 2) -> ReconcileReplicas trims excess.
	a1New := startTestAgent(t)
	mgr.Register(node.Node{
		ID: "n1", RoleMode: node.RoleStorageOnly, Region: "cn-north", Endpoint: a1New.URL,
		DiskType: node.DiskSSD, TotalBytes: 5000, FreeBytes: 5000, MaxBWMbps: 500,
	})
	_ = svc.driverFor(node.Node{ID: "n1", Endpoint: a1New.URL}).Put(ctx, rec.Hash, bytes.NewReader(payload), int64(len(payload)), driver.ObjectMeta{Key: rec.Hash})

	res2, err := svc.ReconcileReplicas(ctx)
	if err != nil || res2.TrimmedReplicas != 1 {
		t.Fatalf("expected 1 trimmed replica after n1 recovery, got res=%+v err=%v", res2, err)
	}
	if len(rec.NodeIDs) != 2 {
		t.Fatalf("expected exactly 2 replicas after trim, got %d (%+v)", len(rec.NodeIDs), rec.NodeIDs)
	}
}
