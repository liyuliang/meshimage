package native

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"math"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/liyuliang/meshimage/server/agent"
	"github.com/liyuliang/meshimage/server/internal/app/album"
	"github.com/liyuliang/meshimage/server/internal/control/config"
	"github.com/liyuliang/meshimage/server/internal/control/migrator"
	"github.com/liyuliang/meshimage/server/internal/control/node"
	"github.com/liyuliang/meshimage/server/internal/control/scheduler"
	"github.com/liyuliang/meshimage/server/internal/driver/awss3"
	"github.com/liyuliang/meshimage/server/internal/driver/localcache"
)

func startSimulatedAgent(t *testing.T) *httptest.Server {
	t.Helper()
	drv, err := localcache.New(t.TempDir(), 100*1024*1024)
	if err != nil {
		t.Fatalf("init localcache: %v", err)
	}
	srv := httptest.NewServer(agent.NewServer(drv))
	t.Cleanup(srv.Close)
	return srv
}

func createInvite(t *testing.T, client *http.Client, baseURL string, maxUses int) string {
	t.Helper()
	body, _ := json.Marshal(node.CreateInviteRequest{MaxUses: maxUses, ExpiresInMinutes: 30})
	resp, err := client.Post(baseURL+"/api/v1/nodes/invites", "application/json", bytes.NewReader(body))
	if err != nil {
		t.Fatalf("create invite: %v", err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusCreated {
		t.Fatalf("create invite status=%d", resp.StatusCode)
	}
	var inv node.Invite
	if err := json.NewDecoder(resp.Body).Decode(&inv); err != nil {
		t.Fatalf("decode invite: %v", err)
	}
	return inv.InviteURL
}

func TestSimulatedUploadAndClusterLifecycle(t *testing.T) {
	aEast := startSimulatedAgent(t)
	aSouth := startSimulatedAgent(t)
	aWest := startSimulatedAgent(t)

	mgr := node.NewManager()
	invites := node.NewInviteManager()
	svc := migrator.NewService(mgr, scheduler.Config{DefaultMaxUsagePct: 85, MinFreeBytes: 0})
	gw := httptest.NewServer(NewRouter(mgr, svc, invites))
	defer gw.Close()

	client := gw.Client()

	// 0. Uninvited registration must be rejected (401 Unauthorized).
	unauthBody, _ := json.Marshal(node.Node{ID: "rogue-node"})
	unauthResp, err := client.Post(gw.URL+"/api/v1/nodes/register", "application/json", bytes.NewReader(unauthBody))
	if err != nil {
		t.Fatalf("unauth register failed: %v", err)
	}
	_ = unauthResp.Body.Close()
	if unauthResp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401 without invite token, got %d", unauthResp.StatusCode)
	}

	// 1. Generate an invite URL (max_uses=3) and join 3 simulated nodes via agent.JoinViaInvite.
	inviteURL := createInvite(t, client, gw.URL, 3)
	ctx := context.Background()

	for _, n := range []node.Node{
		{
			ID: "sim-east", RoleMode: node.RoleHybrid, Region: "cn-east", Endpoint: aEast.URL,
			DiskType: node.DiskSSD, TotalBytes: 10000, FreeBytes: 9000, MaxBWMbps: 1000,
		},
		{
			ID: "sim-south", RoleMode: node.RoleStorageOnly, Region: "cn-south", Endpoint: aSouth.URL,
			DiskType: node.DiskHDD, TotalBytes: 10000, FreeBytes: 9000, MaxBWMbps: 500,
		},
		{
			ID: "sim-west", RoleMode: node.RoleStorageOnly, Region: "cn-west", Endpoint: aWest.URL,
			DiskType: node.DiskSSD, TotalBytes: 10000, FreeBytes: 9000, MaxBWMbps: 500,
		},
	} {
		if _, _, err := agent.JoinViaInvite(ctx, inviteURL, n); err != nil {
			t.Fatalf("JoinViaInvite %s failed: %v", n.ID, err)
		}
	}

	// 2. Simulate photo upload (2 replicas, preferred region cn-east).
	photo := []byte("simulated-photo-upload-jpeg-data-payload-001")
	putReq, _ := http.NewRequest(http.MethodPut, gw.URL+"/api/v1/objects?region=cn-east&replicas=2", bytes.NewReader(photo))
	putReq.Header.Set("Content-Type", "image/jpeg")
	putResp, err := client.Do(putReq)
	if err != nil {
		t.Fatalf("PUT object failed: %v", err)
	}
	defer putResp.Body.Close()
	if putResp.StatusCode != http.StatusCreated {
		t.Fatalf("expected 201 Created, got %d", putResp.StatusCode)
	}

	var rec struct {
		Hash    string          `json:"Hash"`
		NodeIDs map[string]bool `json:"NodeIDs"`
	}
	if err := json.NewDecoder(putResp.Body).Decode(&rec); err != nil {
		t.Fatalf("decode upload response: %v", err)
	}
	if len(rec.Hash) != 64 || len(rec.NodeIDs) != 2 {
		t.Fatalf("unexpected upload record: %+v", rec)
	}

	// 3. Simulate duplicate upload -> instant deduplication returns same Hash.
	dupReq, _ := http.NewRequest(http.MethodPut, gw.URL+"/api/v1/objects?region=cn-south&replicas=2", bytes.NewReader(photo))
	dupResp, err := client.Do(dupReq)
	if err != nil {
		t.Fatalf("duplicate PUT failed: %v", err)
	}
	defer dupResp.Body.Close()
	var dupRec struct {
		Hash string `json:"Hash"`
	}
	_ = json.NewDecoder(dupResp.Body).Decode(&dupRec)
	if dupRec.Hash != rec.Hash {
		t.Fatalf("expected deduplicated hash %s, got %s", rec.Hash, dupRec.Hash)
	}

	// 4. Simulate download from gateway.
	getResp, err := client.Get(gw.URL + "/api/v1/objects/" + rec.Hash + "?region=cn-east")
	if err != nil {
		t.Fatalf("GET object failed: %v", err)
	}
	downloaded, _ := io.ReadAll(getResp.Body)
	_ = getResp.Body.Close()
	if !bytes.Equal(downloaded, photo) {
		t.Fatalf("downloaded bytes mismatch")
	}

	// 5. Removing sim-east directly before decommission must return 409 Conflict.
	delReq, _ := http.NewRequest(http.MethodDelete, gw.URL+"/api/v1/nodes/sim-east", nil)
	delResp, err := client.Do(delReq)
	if err != nil {
		t.Fatalf("DELETE node failed: %v", err)
	}
	_ = delResp.Body.Close()
	if delResp.StatusCode != http.StatusConflict {
		t.Fatalf("expected 409 Conflict before decommission, got %d", delResp.StatusCode)
	}

	// 6. Evaluate & execute decommission via HTTP, then safely remove sim-east.
	decResp, err := client.Post(gw.URL+"/api/v1/nodes/sim-east/decommission/start", "application/json", nil)
	if err != nil {
		t.Fatalf("decommission start failed: %v", err)
	}
	_ = decResp.Body.Close()
	if decResp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 OK for decommission, got %d", decResp.StatusCode)
	}

	delReq2, _ := http.NewRequest(http.MethodDelete, gw.URL+"/api/v1/nodes/sim-east", nil)
	delResp2, err := client.Do(delReq2)
	if err != nil {
		t.Fatalf("DELETE node after decommission failed: %v", err)
	}
	_ = delResp2.Body.Close()
	if delResp2.StatusCode != http.StatusNoContent {
		t.Fatalf("expected 204 No Content after decommission, got %d", delResp2.StatusCode)
	}

	// 7. Photo remains intact and downloadable after sim-east removal.
	getResp2, err := client.Get(gw.URL + "/api/v1/objects/" + rec.Hash)
	if err != nil {
		t.Fatalf("GET object after node removal failed: %v", err)
	}
	downloaded2, _ := io.ReadAll(getResp2.Body)
	_ = getResp2.Body.Close()
	if !bytes.Equal(downloaded2, photo) {
		t.Fatalf("downloaded bytes mismatch after node removal")
	}
}

func TestAppRoutes_HTTPIntegration(t *testing.T) {
	mgr := node.NewManager()
	invites := node.NewInviteManager()
	svc := migrator.NewService(mgr, scheduler.Config{DefaultMaxUsagePct: 85, MinFreeBytes: 0})
	gw := httptest.NewServer(NewRouter(mgr, svc, invites))
	defer gw.Close()
	c := gw.Client()

	// 1. Create users.
	u1Resp, err := c.Post(gw.URL+"/app/v1/auth/users", "application/json", bytes.NewBufferString(`{"username":"alice"}`))
	if err != nil || u1Resp.StatusCode != http.StatusCreated {
		t.Fatalf("create alice failed: err=%v status=%v", err, u1Resp)
	}
	_ = u1Resp.Body.Close()
	u2Resp, err := c.Post(gw.URL+"/app/v1/auth/users", "application/json", bytes.NewBufferString(`{"username":"bob"}`))
	if err != nil || u2Resp.StatusCode != http.StatusCreated {
		t.Fatalf("create bob failed: err=%v", err)
	}
	_ = u2Resp.Body.Close()

	// 2. Create group & add bob as VIEWER without restore permission.
	gResp, err := c.Post(gw.URL+"/app/v1/groups", "application/json", bytes.NewBufferString(`{"creator_id":1,"name":"Family"}`))
	if err != nil || gResp.StatusCode != http.StatusCreated {
		t.Fatalf("create group failed: err=%v", err)
	}
	_ = gResp.Body.Close()
	mResp, err := c.Post(gw.URL+"/app/v1/groups/1/members", "application/json", bytes.NewBufferString(`{"user_id":2,"role":"VIEWER","can_restore":false}`))
	if err != nil || mResp.StatusCode != http.StatusOK {
		t.Fatalf("add member failed: err=%v", err)
	}
	_ = mResp.Body.Close()

	// 3. Commit asset + batch-check + sync + share + similar-groups + restore(403) + batch-delete.
	cResp, err := c.Post(gw.URL+"/app/v1/backup/commit", "application/json", bytes.NewBufferString(`{
		"owner_id":1,"media_type":"live_photo","mime_type":"image/heic","original_filename":"IMG_1.HEIC",
		"primary_object_hash":"h-live-1","paired_video_hash":"h-mov-1","size_bytes":5000,"phash":15
	}`))
	if err != nil || cResp.StatusCode != http.StatusCreated {
		t.Fatalf("commit asset failed: err=%v", err)
	}
	_ = cResp.Body.Close()

	bcResp, _ := c.Post(gw.URL+"/app/v1/backup/batch-check", "application/json", bytes.NewBufferString(`{"hashes":["h-live-1","h-none"]}`))
	if bcResp.StatusCode != http.StatusOK {
		t.Fatalf("batch-check failed: %d", bcResp.StatusCode)
	}
	_ = bcResp.Body.Close()

	shResp, _ := c.Post(gw.URL+"/app/v1/groups/1/shares", "application/json", bytes.NewBufferString(`{"actor_id":1,"asset_ids":[1]}`))
	if shResp.StatusCode != http.StatusOK {
		t.Fatalf("share failed: %d", shResp.StatusCode)
	}
	_ = shResp.Body.Close()

	syncResp, _ := c.Get(gw.URL + "/app/v1/albums/sync?user_id=2&group_id=1")
	if syncResp.StatusCode != http.StatusOK {
		t.Fatalf("group sync failed: %d", syncResp.StatusCode)
	}
	_ = syncResp.Body.Close()

	simResp, _ := c.Get(gw.URL + "/app/v1/albums/similar-groups?user_id=1")
	if simResp.StatusCode != http.StatusOK {
		t.Fatalf("similar-groups failed: %d", simResp.StatusCode)
	}
	_ = simResp.Body.Close()

	// Bob (can_restore=false) trying to restore must get 403 Forbidden.
	restResp, _ := c.Post(gw.URL+"/app/v1/assets/1/restore", "application/json", bytes.NewBufferString(`{"actor_id":2}`))
	if restResp.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 Forbidden on unauthorized restore, got %d", restResp.StatusCode)
	}
	_ = restResp.Body.Close()

	// Restoring non-existent asset must return 404.
	rest404, _ := c.Post(gw.URL+"/app/v1/assets/999/restore", "application/json", bytes.NewBufferString(`{"actor_id":1}`))
	if rest404.StatusCode != http.StatusNotFound {
		t.Fatalf("expected 404 Not Found, got %d", rest404.StatusCode)
	}
	_ = rest404.Body.Close()

	delResp, _ := c.Post(gw.URL+"/app/v1/assets/batch-delete", "application/json", bytes.NewBufferString(`{"actor_id":1,"asset_ids":[1]}`))
	if delResp.StatusCode != http.StatusOK {
		t.Fatalf("batch-delete failed: %d", delResp.StatusCode)
	}
	_ = delResp.Body.Close()
}

func TestRoleIsolationAndQuota(t *testing.T) {
	appSvc := album.NewService()
	_, adminUser, err := appSvc.EnsureInitialAdmin("admin", "admin-pass-123", album.DefaultAdminQuotaBytes)
	if err != nil {
		t.Fatalf("EnsureInitialAdmin: %v", err)
	}
	normalUser, err := appSvc.FindOrCreateByOIDC("sub-123", "alice", "alice@example.com", "", 0)
	if err != nil {
		t.Fatalf("FindOrCreateByOIDC: %v", err)
	}
	if normalUser.Role != "user" {
		t.Fatalf("expected OIDC user role 'user', got %q", normalUser.Role)
	}
	if normalUser.QuotaBytes != album.DefaultUserQuotaBytes {
		t.Fatalf("expected OIDC user default 5GB quota (%d), got %d", album.DefaultUserQuotaBytes, normalUser.QuotaBytes)
	}

	// Also create a password-based ordinary user for login testing
	bob, err := appSvc.CreateUserWithAuth("bob", "bob-pass", "user", 0)
	if err != nil {
		t.Fatalf("CreateUserWithAuth: %v", err)
	}

	nodes := node.NewManager()
	mig := migrator.NewService(nodes, scheduler.Config{})
	handler := NewRouterWithOptions(RouterOptions{
		Nodes:       nodes,
		Migrator:    mig,
		App:         appSvc,
		RequireAuth: true,
	})
	srv := httptest.NewServer(handler)
	defer srv.Close()

	c := srv.Client()

	myphotoSrv := httptest.NewServer(NewMyPhotoRouter(RouterOptions{
		Nodes:       nodes,
		Migrator:    mig,
		App:         appSvc,
		RequireAuth: true,
	}))
	defer myphotoSrv.Close()

	// MyPhoto dedicated port HTML shell must be reachable publicly at /
	myphotoResp, err := c.Get(myphotoSrv.URL + "/")
	if err != nil || myphotoResp.StatusCode != http.StatusOK {
		t.Fatalf("GET / on myphoto port failed: err=%v status=%v", err, myphotoResp)
	}
	_ = myphotoResp.Body.Close()

	// Admin endpoints must not be exposed on the MyPhoto user port
	if resp, err := c.Get(myphotoSrv.URL + "/api/v1/nodes"); err != nil || resp.StatusCode != http.StatusNotFound {
		t.Fatalf("expected 404 for /api/v1/nodes on myphoto port, got err=%v status=%v", err, resp)
	}

	login := func(username, password string) string {
		body, _ := json.Marshal(map[string]string{"username": username, "password": password})
		resp, err := c.Post(srv.URL+"/app/v1/auth/login", "application/json", bytes.NewReader(body))
		if err != nil || resp.StatusCode != http.StatusOK {
			t.Fatalf("login %s failed: err=%v", username, err)
		}
		defer resp.Body.Close()
		var out struct {
			Token string `json:"token"`
		}
		_ = json.NewDecoder(resp.Body).Decode(&out)
		return out.Token
	}

	adminTok := login("admin", "admin-pass-123")
	bobTok := login("bob", "bob-pass")

	doReq := func(method, path, tok string, body []byte) *http.Response {
		req, _ := http.NewRequest(method, srv.URL+path, bytes.NewReader(body))
		if tok != "" {
			req.Header.Set("Authorization", "Bearer "+tok)
		}
		req.Header.Set("Content-Type", "application/json")
		resp, err := c.Do(req)
		if err != nil {
			t.Fatalf("%s %s failed: %v", method, path, err)
		}
		return resp
	}

	// Ordinary user must get 403 on admin endpoints
	if resp := doReq(http.MethodGet, "/api/v1/admin/users", bobTok, nil); resp.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 for user on /api/v1/admin/users, got %d", resp.StatusCode)
	}
	if resp := doReq(http.MethodGet, "/api/v1/nodes", bobTok, nil); resp.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 for user on /api/v1/nodes, got %d", resp.StatusCode)
	}
	if resp := doReq(http.MethodGet, "/api/v1/external-storages", bobTok, nil); resp.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 for user on /api/v1/external-storages, got %d", resp.StatusCode)
	}

	// Admin can list users and update Bob's quota to 10GB
	if resp := doReq(http.MethodGet, "/api/v1/admin/users", adminTok, nil); resp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 for admin on /api/v1/admin/users, got %d", resp.StatusCode)
	}
	qBody, _ := json.Marshal(map[string]int64{"quota_bytes": 10 * 1024 * 1024 * 1024})
	if resp := doReq(http.MethodPut, fmt.Sprintf("/api/v1/admin/users/%d/quota", bob.ID), adminTok, qBody); resp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 updating quota, got %d", resp.StatusCode)
	}

	// Admin commits an asset; Bob cannot view admin's asset via /media/v1/assets/1/original
	_, err = appSvc.CommitAsset(album.CommitRequest{
		OwnerID:           adminUser.ID,
		MediaType:         album.MediaPhoto,
		OriginalFilename:  "secret.jpg",
		PrimaryObjectHash: "hash-admin-secret",
		SizeBytes:         123,
	})
	if err != nil {
		t.Fatalf("CommitAsset: %v", err)
	}
	if resp := doReq(http.MethodGet, "/media/v1/assets/1/original", bobTok, nil); resp.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 when bob accesses admin asset, got %d", resp.StatusCode)
	}
}

func TestAppUpdateSemverFromReleaseMeta(t *testing.T) {
	metaSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/meshimage-android.apk.meta.json" {
			_, _ = w.Write([]byte(`{"version":"1.0.4+9999999","build_time":"2026-11-30 17:30:00 UTC"}`))
			return
		}
		http.NotFound(w, r)
	}))
	defer metaSrv.Close()
	t.Setenv("MESHIMAGE_RELEASE_META_BASE", metaSrv.URL)

	nodes := node.NewManager()
	mig := migrator.NewService(nodes, scheduler.Config{})
	srv := httptest.NewServer(NewRouter(nodes, mig, nil))
	defer srv.Close()

	// Current 1.0.4 vs remote 1.0.4+9999999 -> has_update must be false
	resp, err := srv.Client().Get(srv.URL + "/api/v1/app/update?platform=android&current_version=1.0.4")
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("GET /api/v1/app/update failed: %v", err)
	}
	var out struct {
		LatestVersion string `json:"latest_version"`
		HasUpdate     bool   `json:"has_update"`
	}
	_ = json.NewDecoder(resp.Body).Decode(&out)
	_ = resp.Body.Close()
	if out.LatestVersion != "1.0.4+9999999" || out.HasUpdate {
		t.Fatalf("unexpected update response for 1.0.4: %+v", out)
	}

	// Current 1.0.3 vs remote 1.0.4+9999999 -> has_update must be true
	resp2, err := srv.Client().Get(srv.URL + "/api/v1/app/update?platform=android&current_version=1.0.3")
	if err != nil || resp2.StatusCode != http.StatusOK {
		t.Fatalf("GET /api/v1/app/update (1.0.3) failed: %v", err)
	}
	var out2 struct {
		HasUpdate bool `json:"has_update"`
	}
	_ = json.NewDecoder(resp2.Body).Decode(&out2)
	_ = resp2.Body.Close()
	if !out2.HasUpdate {
		t.Fatalf("expected has_update=true for 1.0.3 -> 1.0.4+9999999")
	}
}

func TestUserTierLoginRegionAndPinnedExternalStorage(t *testing.T) {
	appSvc := album.NewService()
	_, _, _ = appSvc.EnsureInitialAdmin("admin", "admin-pass", album.DefaultAdminQuotaBytes)
	bob, _ := appSvc.CreateUserWithAuth("bob", "bob-pass", "user", 0)

	nodes := node.NewManager()
	// Register two storage nodes: one local agent and one external OSS node
	a1 := startSimulatedAgent(t)
	a2 := startSimulatedAgent(t)
	nodes.Register(node.Node{
		ID: "node-local-1", RoleMode: node.RoleStorageOnly, DriverType: "MESH_AGENT",
		Region: "cn-north", DiskType: node.DiskSSD, Endpoint: a1.URL,
		TotalBytes: 1024 * 1024 * 1024, FreeBytes: 1024 * 1024 * 1024, MaxBWMbps: 500,
	})
	nodes.Register(node.Node{
		ID: "oss-pinned-1", RoleMode: node.RoleStorageOnly, DriverType: "ALIYUN_OSS",
		Region: "cn-guangzhou", DiskType: node.DiskCloudObject, Endpoint: a2.URL,
		TotalBytes: 2 * 1024 * 1024 * 1024, FreeBytes: 2 * 1024 * 1024 * 1024, MaxBWMbps: 1000,
	})
	mig := migrator.NewService(nodes, scheduler.Config{})
	srv := httptest.NewServer(NewRouterWithOptions(RouterOptions{
		Nodes:       nodes,
		Migrator:    mig,
		App:         appSvc,
		RequireAuth: true,
	}))
	defer srv.Close()
	c := srv.Client()

	login := func(username, password, headerRegion string) string {
		body, _ := json.Marshal(map[string]string{"username": username, "password": password})
		req, _ := http.NewRequest(http.MethodPost, srv.URL+"/app/v1/auth/login", bytes.NewReader(body))
		req.Header.Set("Content-Type", "application/json")
		if headerRegion != "" {
			req.Header.Set("X-Client-Region", headerRegion)
		}
		resp, err := c.Do(req)
		if err != nil || resp.StatusCode != http.StatusOK {
			t.Fatalf("login %s failed: err=%v", username, err)
		}
		defer resp.Body.Close()
		var out struct {
			Token string `json:"token"`
		}
		_ = json.NewDecoder(resp.Body).Decode(&out)
		return out.Token
	}

	adminTok := login("admin", "admin-pass", "")
	bobTok := login("bob", "bob-pass", "cn-guangzhou")

	// Verify Bob's login region was recorded
	bobAfterLogin, _ := appSvc.GetUser(bob.ID)
	if bobAfterLogin.LastLoginRegion != "cn-guangzhou" || bobAfterLogin.LastLoginAt == nil {
		t.Fatalf("expected bob last_login_region=cn-guangzhou, got %+v", bobAfterLogin)
	}

	// Admin sets Bob's tier to vip and pinned_storage_id to oss-pinned-1
	doAdminPut := func(path string, payload map[string]string) {
		b, _ := json.Marshal(payload)
		req, _ := http.NewRequest(http.MethodPut, srv.URL+path, bytes.NewReader(b))
		req.Header.Set("Authorization", "Bearer "+adminTok)
		req.Header.Set("Content-Type", "application/json")
		resp, err := c.Do(req)
		if err != nil || resp.StatusCode != http.StatusOK {
			t.Fatalf("PUT %s failed: err=%v status=%v", path, err, resp)
		}
		_ = resp.Body.Close()
	}
	doAdminPut(fmt.Sprintf("/api/v1/admin/users/%d/tier", bob.ID), map[string]string{"tier": "vip"})
	doAdminPut(fmt.Sprintf("/api/v1/admin/users/%d/storage", bob.ID), map[string]string{"pinned_storage_id": "oss-pinned-1"})

	// Bob uploads an object: it must be placed ONLY on oss-pinned-1
	upReq, _ := http.NewRequest(http.MethodPut, srv.URL+"/api/v1/objects?replicas=2", bytes.NewBufferString("pinned-oss-payload"))
	upReq.Header.Set("Authorization", "Bearer "+bobTok)
	upResp, err := c.Do(upReq)
	if err != nil || upResp.StatusCode != http.StatusCreated {
		t.Fatalf("PUT /api/v1/objects failed: err=%v status=%v", err, upResp)
	}
	var rec migrator.ObjectRecord
	_ = json.NewDecoder(upResp.Body).Decode(&rec)
	_ = upResp.Body.Close()
	if len(rec.NodeIDs) != 1 || !rec.NodeIDs["oss-pinned-1"] {
		t.Fatalf("expected object placed strictly on oss-pinned-1, got %+v", rec.NodeIDs)
	}
}

func TestDirectTransferExternalStorage(t *testing.T) {
	appSvc := album.NewService()
	_, adminUser, _ := appSvc.EnsureInitialAdmin("admin", "admin-pass", album.DefaultAdminQuotaBytes)
	cfgMgr := config.NewManager("test-master-key", nil)

	cred, err := cfgMgr.SaveCredential("s3-direct", "AWS_S3", "https://s3.example.com", "us-east-1", "photos", "ak-test", "sk-test")
	if err != nil {
		t.Fatalf("SaveCredential: %v", err)
	}
	s3Drv := awss3.New(awss3.Config{
		Endpoint:        "https://s3.example.com",
		Region:          "us-east-1",
		Bucket:          "photos",
		AccessKeyID:     "ak-test",
		SecretAccessKey: "sk-test",
		UsePathStyle:    true,
	})
	nodes := node.NewManager()
	nodes.Register(node.Node{
		ID: "s3-photos", RoleMode: node.RoleStorageOnly, DriverType: "AWS_S3",
		Region: "us-east-1", DiskType: node.DiskCloudObject,
		TotalBytes: 1024 * 1024 * 1024, FreeBytes: 1024 * 1024 * 1024, MaxBWMbps: 1000,
	})
	mig := migrator.NewService(nodes, scheduler.Config{})
	mig.RegisterDriver("s3-photos", s3Drv)

	srv := httptest.NewServer(NewRouterWithOptions(RouterOptions{
		Nodes:       nodes,
		Migrator:    mig,
		App:         appSvc,
		Config:      cfgMgr,
		RequireAuth: true,
	}))
	defer srv.Close()

	// Disable redirect following to assert 302 Location directly
	c := &http.Client{
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}

	loginBody, _ := json.Marshal(map[string]string{"username": "admin", "password": "admin-pass"})
	lResp, _ := c.Post(srv.URL+"/app/v1/auth/login", "application/json", bytes.NewReader(loginBody))
	var lOut struct {
		Token string `json:"token"`
	}
	_ = json.NewDecoder(lResp.Body).Decode(&lOut)
	_ = lResp.Body.Close()

	// 1. Default mode must be server relay (direct_upload = false)
	initBody := []byte(`{"object_hash":"abcd1234","content_type":"image/jpeg","size_bytes":100,"replicas":1}`)
	req1, _ := http.NewRequest(http.MethodPost, srv.URL+"/app/v1/backup/upload-init", bytes.NewReader(initBody))
	req1.Header.Set("Authorization", "Bearer "+lOut.Token)
	resp1, _ := c.Do(req1)
	var out1 struct {
		DirectUpload bool   `json:"direct_upload"`
		UploadPath   string `json:"upload_path"`
	}
	_ = json.NewDecoder(resp1.Body).Decode(&out1)
	_ = resp1.Body.Close()
	if out1.DirectUpload || out1.UploadPath == "" {
		t.Fatalf("expected default relay mode, got %+v", out1)
	}

	// 2. Admin switches s3-photos to direct_transfer = true
	tmReq, _ := http.NewRequest(http.MethodPut, fmt.Sprintf("%s/api/v1/external-storages/%d/transfer-mode", srv.URL, cred.ID), bytes.NewBufferString(`{"direct_transfer":true}`))
	tmReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	tmResp, err := c.Do(tmReq)
	if err != nil || tmResp.StatusCode != http.StatusOK {
		t.Fatalf("PUT transfer-mode failed: err=%v resp=%v", err, tmResp)
	}
	_ = tmResp.Body.Close()

	// 3. upload-init now returns direct_upload = true + presigned upload_url
	req2, _ := http.NewRequest(http.MethodPost, srv.URL+"/app/v1/backup/upload-init", bytes.NewReader(initBody))
	req2.Header.Set("Authorization", "Bearer "+lOut.Token)
	resp2, _ := c.Do(req2)
	var out2 struct {
		DirectUpload bool   `json:"direct_upload"`
		UploadURL    string `json:"upload_url"`
		TargetNodeID string `json:"target_node_id"`
	}
	_ = json.NewDecoder(resp2.Body).Decode(&out2)
	_ = resp2.Body.Close()
        if !out2.DirectUpload || out2.UploadURL == "" || out2.TargetNodeID != "s3-photos" {
                t.Fatalf("expected direct_upload response, got %+v", out2)
        }
        expectedNSKey := fmt.Sprintf("u_%d/originals/abcd1234", adminUser.ID)
        if !strings.Contains(out2.UploadURL, expectedNSKey) {
                t.Fatalf("expected namespaced OSS/S3 object key %q in presigned URL, got %q", expectedNSKey, out2.UploadURL)
        }

	// 4. commit with storage_node_id registers the object, and GET /media/v1/assets/1/original redirects 302 to S3 presigned URL
	cBody, _ := json.Marshal(map[string]any{
		"owner_id":            adminUser.ID,
		"media_type":          "photo",
		"mime_type":           "image/jpeg",
		"original_filename":   "direct.jpg",
		"primary_object_hash": "abcd1234",
		"size_bytes":          100,
		"storage_node_id":     out2.TargetNodeID,
	})
	cReq, _ := http.NewRequest(http.MethodPost, srv.URL+"/app/v1/backup/commit", bytes.NewReader(cBody))
	cReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	cResp, _ := c.Do(cReq)
	if cResp.StatusCode != http.StatusCreated {
		t.Fatalf("commit failed: %d", cResp.StatusCode)
	}
	_ = cResp.Body.Close()

	gReq, _ := http.NewRequest(http.MethodGet, srv.URL+"/media/v1/assets/1/original", nil)
	gReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	gResp, _ := c.Do(gReq)
	_ = gResp.Body.Close()
	if gResp.StatusCode != http.StatusFound || gResp.Header.Get("Location") == "" {
		t.Fatalf("expected 302 redirect to presigned URL, got %d loc=%q", gResp.StatusCode, gResp.Header.Get("Location"))
	}
}

func TestAssetUpdateCRUD(t *testing.T) {
	appSvc := album.NewService()
	_, alice, _ := appSvc.EnsureInitialAdmin("alice-crud", "pass-alice", album.DefaultUserQuotaBytes)
	_, err := appSvc.CreateUserWithAuth("bob-crud", "pass-bob", "user", 0)
	if err != nil {
		t.Fatalf("CreateUserWithAuth: %v", err)
	}

	nodes := node.NewManager()
	srv := httptest.NewServer(NewRouterWithOptions(RouterOptions{
		Nodes:       nodes,
		Migrator:    migrator.NewService(nodes, scheduler.Config{}),
		App:         appSvc,
		RequireAuth: true,
	}))
	defer srv.Close()

	login := func(user, pass string) string {
		b, _ := json.Marshal(map[string]string{"username": user, "password": pass})
		resp, _ := http.Post(srv.URL+"/app/v1/auth/login", "application/json", bytes.NewReader(b))
		var out struct {
			Token string `json:"token"`
		}
		_ = json.NewDecoder(resp.Body).Decode(&out)
		_ = resp.Body.Close()
		return out.Token
	}

	aliceTok := login("alice-crud", "pass-alice")
	bobTok := login("bob-crud", "pass-bob")

	// Alice commits an asset via HTTP endpoint
	cBody, _ := json.Marshal(map[string]any{
		"owner_id":            alice.ID,
		"media_type":          "photo",
		"mime_type":           "image/jpeg",
		"original_filename":   "IMG_0001.JPG",
		"primary_object_hash": "hash-crud-001",
		"size_bytes":          1234,
	})
	cReq, _ := http.NewRequest(http.MethodPost, srv.URL+"/app/v1/backup/commit", bytes.NewReader(cBody))
	cReq.Header.Set("Authorization", "Bearer "+aliceTok)
	cResp, err := http.DefaultClient.Do(cReq)
	if err != nil || cResp.StatusCode != http.StatusCreated {
		t.Fatalf("commit failed: err=%v resp=%v", err, cResp)
	}
	var asset album.MediaAsset
	_ = json.NewDecoder(cResp.Body).Decode(&asset)
	_ = cResp.Body.Close()

	// Owner can rename/update asset & backfill thumb_sm_hash via PATCH
	req, _ := http.NewRequest(http.MethodPatch, fmt.Sprintf("%s/app/v1/assets/%d", srv.URL, asset.ID), bytes.NewBufferString(`{"original_filename":"vacation_cover.jpg","is_screenshot":true,"thumb_sm_hash":"hash-video-cover-sm"}`))
	req.Header.Set("Authorization", "Bearer "+aliceTok)
	resp, err := http.DefaultClient.Do(req)
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("owner PATCH failed: err=%v resp=%v", err, resp)
	}
	var updated album.MediaAsset
	_ = json.NewDecoder(resp.Body).Decode(&updated)
	_ = resp.Body.Close()
	if updated.OriginalFilename != "vacation_cover.jpg" || !updated.IsScreenshot || updated.ThumbSMHash != "hash-video-cover-sm" {
		t.Fatalf("unexpected updated asset: %+v", updated)
	}

	// Non-owner receives 403 Forbidden
	req2, _ := http.NewRequest(http.MethodPatch, fmt.Sprintf("%s/app/v1/assets/%d", srv.URL, asset.ID), bytes.NewBufferString(`{"original_filename":"hijack.jpg"}`))
	req2.Header.Set("Authorization", "Bearer "+bobTok)
	resp2, err := http.DefaultClient.Do(req2)
	if err != nil {
		t.Fatalf("non-owner PATCH error: %v", err)
	}
	_ = resp2.Body.Close()
	if resp2.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 for non-owner PATCH, got %d", resp2.StatusCode)
	}
}

func TestCommitPreservesFileCapturedAt(t *testing.T) {
	appSvc := album.NewService()
	_, alice, _ := appSvc.EnsureInitialAdmin("alice-time", "pass-time", album.DefaultUserQuotaBytes)
	nodes := node.NewManager()
	srv := httptest.NewServer(NewRouterWithOptions(RouterOptions{
		Nodes:       nodes,
		Migrator:    migrator.NewService(nodes, scheduler.Config{}),
		App:         appSvc,
		RequireAuth: true,
	}))
	defer srv.Close()

	b, _ := json.Marshal(map[string]string{"username": "alice-time", "password": "pass-time"})
	lResp, _ := http.Post(srv.URL+"/app/v1/auth/login", "application/json", bytes.NewReader(b))
	var lOut struct {
		Token string `json:"token"`
	}
	_ = json.NewDecoder(lResp.Body).Decode(&lOut)
	_ = lResp.Body.Close()

	cBody, _ := json.Marshal(map[string]any{
		"owner_id":            alice.ID,
		"media_type":          "video",
		"mime_type":           "video/mp4",
		"original_filename":   "VID_20210501.mp4",
		"primary_object_hash": "hash-time-001",
		"size_bytes":          4096,
		"captured_at":         "2021-05-01T08:30:00Z",
	})
	cReq, _ := http.NewRequest(http.MethodPost, srv.URL+"/app/v1/backup/commit", bytes.NewReader(cBody))
	cReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	cResp, err := http.DefaultClient.Do(cReq)
	if err != nil || cResp.StatusCode != http.StatusCreated {
		t.Fatalf("commit failed: err=%v resp=%v", err, cResp)
	}
	_ = cResp.Body.Close()

	sReq, _ := http.NewRequest(http.MethodGet, fmt.Sprintf("%s/app/v1/albums/sync?user_id=%d", srv.URL, alice.ID), nil)
	sReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	sResp, err := http.DefaultClient.Do(sReq)
	if err != nil || sResp.StatusCode != http.StatusOK {
		t.Fatalf("sync failed: err=%v resp=%v", err, sResp)
	}
	var syncOut struct {
		Assets []album.MediaAsset `json:"assets"`
	}
	_ = json.NewDecoder(sResp.Body).Decode(&syncOut)
	_ = sResp.Body.Close()
	if len(syncOut.Assets) != 1 || syncOut.Assets[0].CapturedAt == nil {
		t.Fatalf("expected captured_at persisted, got %+v", syncOut.Assets)
	}
	if syncOut.Assets[0].CapturedAt.UTC().Format("2006-01-02T15:04:05Z") != "2021-05-01T08:30:00Z" {
		t.Fatalf("expected captured_at=2021-05-01T08:30:00Z, got %v", syncOut.Assets[0].CapturedAt)
	}
}

func TestMyPhotoMetadataAndSmartCategories(t *testing.T) {
	appSvc := album.NewService()
	_, alice, _ := appSvc.EnsureInitialAdmin("alice-cat", "pass-cat", album.DefaultUserQuotaBytes)
	nodes := node.NewManager()
	srv := httptest.NewServer(NewRouterWithOptions(RouterOptions{
		Nodes:       nodes,
		Migrator:    migrator.NewService(nodes, scheduler.Config{}),
		App:         appSvc,
		RequireAuth: true,
	}))
	defer srv.Close()

	b, _ := json.Marshal(map[string]string{"username": "alice-cat", "password": "pass-cat"})
	lResp, _ := http.Post(srv.URL+"/app/v1/auth/login", "application/json", bytes.NewReader(b))
	var lOut struct {
		Token string `json:"token"`
	}
	_ = json.NewDecoder(lResp.Body).Decode(&lOut)
	_ = lResp.Body.Close()

	// 1. Architecture boundary metadata explicitly distinguishes MeshImage base vs MyPhoto app
	archReq, _ := http.NewRequest(http.MethodGet, srv.URL+"/app/v1/meta/architecture", nil)
	archReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	archResp, err := http.DefaultClient.Do(archReq)
	if err != nil || archResp.StatusCode != http.StatusOK {
		t.Fatalf("GET architecture meta failed: err=%v resp=%v", err, archResp)
	}
	var archOut struct {
		BaseLayer        map[string]string `json:"base_layer"`
		ApplicationLayer map[string]string `json:"application_layer"`
	}
	_ = json.NewDecoder(archResp.Body).Decode(&archOut)
	_ = archResp.Body.Close()
	if archOut.BaseLayer["name"] != "MeshImage" || archOut.ApplicationLayer["name"] != "MyPhoto" {
		t.Fatalf("unexpected architecture boundary payload: %+v", archOut)
	}

	// 2. Commit assets with resolution, format, location, exif_json, and smart categories
	commitAsset := func(payload map[string]any) {
		cb, _ := json.Marshal(payload)
		req, _ := http.NewRequest(http.MethodPost, srv.URL+"/app/v1/backup/commit", bytes.NewReader(cb))
		req.Header.Set("Authorization", "Bearer "+lOut.Token)
		resp, err := http.DefaultClient.Do(req)
		if err != nil || resp.StatusCode != http.StatusCreated {
			t.Fatalf("commit failed: err=%v resp=%v", err, resp)
		}
		_ = resp.Body.Close()
	}

	lat, lng := 31.2304, 121.4737
	commitAsset(map[string]any{
		"owner_id":            alice.ID,
		"media_type":          "photo",
		"mime_type":           "image/jpeg",
		"format":              "JPEG",
		"original_filename":   "selfie_shanghai.jpg",
		"primary_object_hash": "hash-selfie-1",
		"size_bytes":          2048,
		"width":               3024,
		"height":              4032,
		"latitude":            lat,
		"longitude":           lng,
		"location":            "上海市",
		"exif_json":           map[string]any{"make": "Apple", "model": "iPhone 16 Pro"},
		"captured_at":         "2024-06-01T10:00:00Z",
	})
	commitAsset(map[string]any{
		"owner_id":            alice.ID,
		"media_type":          "photo",
		"mime_type":           "image/png",
		"original_filename":   "idcard_front.png",
		"primary_object_hash": "hash-idcard-1",
		"size_bytes":          1024,
	})
	commitAsset(map[string]any{
		"owner_id":            alice.ID,
		"media_type":          "photo",
		"mime_type":           "image/jpeg",
		"original_filename":   "contract_scan.jpg",
		"primary_object_hash": "hash-doc-1",
		"size_bytes":          1024,
	})

	catReq, _ := http.NewRequest(http.MethodGet, fmt.Sprintf("%s/app/v1/albums/categories?user_id=%d", srv.URL, alice.ID), nil)
	catReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	catResp, err := http.DefaultClient.Do(catReq)
	if err != nil || catResp.StatusCode != http.StatusOK {
		t.Fatalf("GET categories failed: err=%v resp=%v", err, catResp)
	}
	var catOut struct {
		Categories []album.AlbumCategorySummary `json:"categories"`
	}
	_ = json.NewDecoder(catResp.Body).Decode(&catOut)
	_ = catResp.Body.Close()
	if len(catOut.Categories) != 8 {
		t.Fatalf("expected 8 smart album categories, got %d", len(catOut.Categories))
	}
	counts := map[string]int{}
	for _, c := range catOut.Categories {
		counts[c.Key] = c.Count
	}
	if counts["selfie"] != 1 || counts["people"] != 1 || counts["location"] != 1 || counts["idcard"] != 1 || counts["document"] != 1 {
		t.Fatalf("unexpected smart album category counts: %+v", counts)
	}
}

func TestChunkedResumableUploadAndRangeDownload(t *testing.T) {
	t.Setenv("MESHIMAGE_CHUNK_DIR", t.TempDir())
	appSvc := album.NewService()
	_, alice, _ := appSvc.EnsureInitialAdmin("alice-chunk", "pass-chunk", album.DefaultUserQuotaBytes)
	nodes := node.NewManager()
	lc, err := localcache.New(t.TempDir(), 50*1024*1024)
	if err != nil {
		t.Fatalf("localcache: %v", err)
	}
	nodes.Register(node.Node{
		ID: "local-chunk-1", RoleMode: node.RoleStorageOnly, DriverType: "LOCAL_CACHE",
		Region: "local", DiskType: node.DiskSSD,
		TotalBytes: 50 * 1024 * 1024, FreeBytes: 50 * 1024 * 1024, MaxBWMbps: 1000,
	})
	mig := migrator.NewService(nodes, scheduler.Config{})
	mig.RegisterDriver("local-chunk-1", lc)

	srv := httptest.NewServer(NewRouterWithOptions(RouterOptions{
		Nodes:       nodes,
		Migrator:    mig,
		App:         appSvc,
		RequireAuth: true,
	}))
	defer srv.Close()

	b, _ := json.Marshal(map[string]string{"username": "alice-chunk", "password": "pass-chunk"})
	lResp, _ := http.Post(srv.URL+"/app/v1/auth/login", "application/json", bytes.NewReader(b))
	var lOut struct {
		Token string `json:"token"`
	}
	_ = json.NewDecoder(lResp.Body).Decode(&lOut)
	_ = lResp.Body.Close()

	// Payload slightly > 64KB (min chunk size = 64KB) so we test 2 chunks cleanly
	payload := bytes.Repeat([]byte("MESHIMAGE_CHUNK_TEST_"), 4000) // 84,000 bytes
	sum := sha256.Sum256(payload)
	objHash := hex.EncodeToString(sum[:])

	initBody, _ := json.Marshal(map[string]any{
		"owner_id":     alice.ID,
		"object_hash":  objHash,
		"content_type": "image/jpeg",
		"size_bytes":   len(payload),
		"chunk_size":   65536,
	})
	initReq, _ := http.NewRequest(http.MethodPost, srv.URL+"/app/v1/backup/chunks/init", bytes.NewReader(initBody))
	initReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	initResp, err := http.DefaultClient.Do(initReq)
	if err != nil || initResp.StatusCode != http.StatusOK {
		t.Fatalf("chunks/init failed: err=%v resp=%v", err, initResp)
	}
	var cInit struct {
		UploadID    string `json:"upload_id"`
		ChunkSize   int    `json:"chunk_size"`
		TotalChunks int    `json:"total_chunks"`
	}
	_ = json.NewDecoder(initResp.Body).Decode(&cInit)
	_ = initResp.Body.Close()
	if cInit.TotalChunks != 2 || cInit.UploadID == "" {
		t.Fatalf("expected 2 chunks, got %+v", cInit)
	}

	// Upload chunk 0 only, then simulate client resume by calling chunks/init again
	put0, _ := http.NewRequest(http.MethodPut, fmt.Sprintf("%s/app/v1/backup/chunks/%s/0", srv.URL, cInit.UploadID), bytes.NewReader(payload[:cInit.ChunkSize]))
	put0.Header.Set("Authorization", "Bearer "+lOut.Token)
	r0, _ := http.DefaultClient.Do(put0)
	if r0.StatusCode != http.StatusOK {
		t.Fatalf("put chunk 0 failed: %d", r0.StatusCode)
	}
	_ = r0.Body.Close()

	// Resume init must report chunk 0 already uploaded
	resReq, _ := http.NewRequest(http.MethodPost, srv.URL+"/app/v1/backup/chunks/init", bytes.NewReader(initBody))
	resReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	resResp, _ := http.DefaultClient.Do(resReq)
	var cRes struct {
		UploadedChunks []int `json:"uploaded_chunks"`
	}
	_ = json.NewDecoder(resResp.Body).Decode(&cRes)
	_ = resResp.Body.Close()
	if len(cRes.UploadedChunks) != 1 || cRes.UploadedChunks[0] != 0 {
		t.Fatalf("expected resumed chunk [0], got %+v", cRes.UploadedChunks)
	}

	// Upload remaining chunk 1 and complete
	put1, _ := http.NewRequest(http.MethodPut, fmt.Sprintf("%s/app/v1/backup/chunks/%s/1", srv.URL, cInit.UploadID), bytes.NewReader(payload[cInit.ChunkSize:]))
	put1.Header.Set("Authorization", "Bearer "+lOut.Token)
	r1, _ := http.DefaultClient.Do(put1)
	_ = r1.Body.Close()

	compReq, _ := http.NewRequest(http.MethodPost, fmt.Sprintf("%s/app/v1/backup/chunks/%s/complete", srv.URL, cInit.UploadID), nil)
	compReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	compResp, err := http.DefaultClient.Do(compReq)
	if err != nil || compResp.StatusCode != http.StatusCreated {
		t.Fatalf("complete failed: err=%v resp=%v", err, compResp)
	}
	_ = compResp.Body.Close()

	// Commit asset and test HTTP 206 Range download on /media/v1/assets/1/original
	cmBody, _ := json.Marshal(map[string]any{
		"owner_id": alice.ID, "media_type": "photo", "mime_type": "image/jpeg",
		"original_filename": "resumable.jpg", "primary_object_hash": objHash, "size_bytes": len(payload),
	})
	cmReq, _ := http.NewRequest(http.MethodPost, srv.URL+"/app/v1/backup/commit", bytes.NewReader(cmBody))
	cmReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	cmResp, _ := http.DefaultClient.Do(cmReq)
	_ = cmResp.Body.Close()

	rngReq, _ := http.NewRequest(http.MethodGet, srv.URL+"/media/v1/assets/1/original", nil)
	rngReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	rngReq.Header.Set("Range", "bytes=100-199")
	rngResp, err := http.DefaultClient.Do(rngReq)
	if err != nil || rngResp.StatusCode != http.StatusPartialContent {
		t.Fatalf("expected 206 Partial Content, got err=%v resp=%v", err, rngResp)
	}
	part, _ := io.ReadAll(rngResp.Body)
	_ = rngResp.Body.Close()
	if !bytes.Equal(part, payload[100:200]) {
		t.Fatalf("range slice mismatch: len=%d", len(part))
	}
}

func TestMediaMetadataExtractionAndThumbGeneration(t *testing.T) {
	// Build minimal 800x600 JPEG with Shanghai GPS EXIF inside APP1
	srcImg := image.NewRGBA(image.Rect(0, 0, 800, 600))
	for y := 0; y < 600; y++ {
		for x := 0; x < 800; x++ {
			srcImg.Set(x, y, color.RGBA{R: uint8(x % 256), G: uint8(y % 256), B: 180, A: 255})
		}
	}
	var jpgBuf bytes.Buffer
	if err := jpeg.Encode(&jpgBuf, srcImg, &jpeg.Options{Quality: 85}); err != nil {
		t.Fatalf("encode jpeg: %v", err)
	}
	rawJpg := jpgBuf.Bytes()

	// Construct minimal big-endian TIFF EXIF with GPSInfo IFD (31.2304N, 121.4737E)
	var tiff bytes.Buffer
	tiff.Write([]byte{'M', 'M', 0x00, 0x2A})
	_ = binary.Write(&tiff, binary.BigEndian, uint32(8))
	// IFD0 at 8: 1 entry (GPSInfo 0x8825 -> offset 26)
	_ = binary.Write(&tiff, binary.BigEndian, uint16(1))
	_ = binary.Write(&tiff, binary.BigEndian, uint16(0x8825))
	_ = binary.Write(&tiff, binary.BigEndian, uint16(4))
	_ = binary.Write(&tiff, binary.BigEndian, uint32(1))
	_ = binary.Write(&tiff, binary.BigEndian, uint32(26))
	_ = binary.Write(&tiff, binary.BigEndian, uint32(0)) // next IFD
	// GPS IFD at 26: 4 entries -> 26 + 2 + 4*12 + 4 = 80
	_ = binary.Write(&tiff, binary.BigEndian, uint16(4))
	// LatRef N
	_ = binary.Write(&tiff, binary.BigEndian, uint16(0x0001))
	_ = binary.Write(&tiff, binary.BigEndian, uint16(2))
	_ = binary.Write(&tiff, binary.BigEndian, uint32(2))
	tiff.Write([]byte{'N', 0, 0, 0})
	// Lat rationals at 80 (3*8=24 bytes)
	_ = binary.Write(&tiff, binary.BigEndian, uint16(0x0002))
	_ = binary.Write(&tiff, binary.BigEndian, uint16(5))
	_ = binary.Write(&tiff, binary.BigEndian, uint32(3))
	_ = binary.Write(&tiff, binary.BigEndian, uint32(80))
	// LngRef E
	_ = binary.Write(&tiff, binary.BigEndian, uint16(0x0003))
	_ = binary.Write(&tiff, binary.BigEndian, uint16(2))
	_ = binary.Write(&tiff, binary.BigEndian, uint32(2))
	tiff.Write([]byte{'E', 0, 0, 0})
	// Lng rationals at 104
	_ = binary.Write(&tiff, binary.BigEndian, uint16(0x0004))
	_ = binary.Write(&tiff, binary.BigEndian, uint16(5))
	_ = binary.Write(&tiff, binary.BigEndian, uint32(3))
	_ = binary.Write(&tiff, binary.BigEndian, uint32(104))
	_ = binary.Write(&tiff, binary.BigEndian, uint32(0))
	// Write rationals: 31 deg, 13.824 min -> 31, 13824/1000, 0; 121 deg, 28.422 min
	for _, r := range [][2]uint32{{31, 1}, {13824, 1000}, {0, 1}, {121, 1}, {28422, 1000}, {0, 1}} {
		_ = binary.Write(&tiff, binary.BigEndian, r[0])
		_ = binary.Write(&tiff, binary.BigEndian, r[1])
	}
	var app1 bytes.Buffer
	app1.Write([]byte{0xFF, 0xE1})
	_ = binary.Write(&app1, binary.BigEndian, uint16(2+6+tiff.Len()))
	app1.Write([]byte("Exif\x00\x00"))
	app1.Write(tiff.Bytes())

	withExif := append([]byte{0xFF, 0xD8}, app1.Bytes()...)
	withExif = append(withExif, rawJpg[2:]...)

	extracted := extractMetadataFromBytes(withExif, "shanghai.jpg", "photo")
	if extracted.Latitude == nil || extracted.Longitude == nil {
		t.Fatalf("expected GPS coordinates extracted from JPEG EXIF")
	}
	if math.Abs(*extracted.Latitude-31.2304) > 0.01 || math.Abs(*extracted.Longitude-121.4737) > 0.01 {
		t.Fatalf("unexpected GPS coords: (%v, %v)", *extracted.Latitude, *extracted.Longitude)
	}
	if !strings.Contains(extracted.Location, "上海") {
		t.Fatalf("expected reverse geocoded city name containing 上海, got %q", extracted.Location)
	}

	// Verify server-side JPEG thumbnail resize
	resized := resizeMaxEdge(srcImg, 320)
	if resized.Bounds().Dx() != 320 || resized.Bounds().Dy() != 240 {
		t.Fatalf("expected 320x240 thumbnail, got %dx%d", resized.Bounds().Dx(), resized.Bounds().Dy())
	}
}

func TestThumbnailFallbackWhenHashesWhitespacePaddedOrMissing(t *testing.T) {
	aLocal := startSimulatedAgent(t)
	appSvc := album.NewService()
	_, alice, _ := appSvc.EnsureInitialAdmin("alice-pad", "pass-pad", album.DefaultUserQuotaBytes)
	nodes := node.NewManager()
	invites := node.NewInviteManager()
	mig := migrator.NewService(nodes, scheduler.Config{DefaultMaxUsagePct: 85, MinFreeBytes: 0})
	srv := httptest.NewServer(NewRouterWithOptions(RouterOptions{
		Nodes:       nodes,
		Invites:     invites,
		Migrator:    mig,
		App:         appSvc,
		RequireAuth: true,
	}))
	defer srv.Close()

	loginBody, _ := json.Marshal(map[string]string{"username": "alice-pad", "password": "pass-pad"})
	lResp, err := http.Post(srv.URL+"/app/v1/auth/login", "application/json", bytes.NewReader(loginBody))
	if err != nil || lResp.StatusCode != http.StatusOK {
		t.Fatalf("login failed: err=%v resp=%v", err, lResp)
	}
	var lOut struct {
		Token string `json:"token"`
	}
	_ = json.NewDecoder(lResp.Body).Decode(&lOut)
	_ = lResp.Body.Close()

	invBody, _ := json.Marshal(node.CreateInviteRequest{MaxUses: 1, ExpiresInMinutes: 30})
	invReq, _ := http.NewRequest(http.MethodPost, srv.URL+"/api/v1/nodes/invites", bytes.NewReader(invBody))
	invReq.Header.Set("Content-Type", "application/json")
	invReq.Header.Set("Authorization", "Bearer "+lOut.Token)
	invResp, err := srv.Client().Do(invReq)
	if err != nil || invResp.StatusCode != http.StatusCreated {
		t.Fatalf("create invite failed: err=%v resp=%v", err, invResp)
	}
	var inv node.Invite
	_ = json.NewDecoder(invResp.Body).Decode(&inv)
	_ = invResp.Body.Close()
	if _, _, err := agent.JoinViaInvite(context.Background(), inv.InviteURL, node.Node{
		ID: "edge-local", RoleMode: node.RoleHybrid, Region: "cn", Endpoint: aLocal.URL,
		DiskType: node.DiskSSD, TotalBytes: 100 << 20, FreeBytes: 100 << 20, MaxBWMbps: 1000,
	}); err != nil {
		t.Fatalf("JoinViaInvite failed: %v", err)
	}

	// Encode a real 400x300 JPEG image into storage so serveGeneratedThumbnail can resize it.
	srcImg := image.NewRGBA(image.Rect(0, 0, 400, 300))
	for y := 0; y < 300; y++ {
		for x := 0; x < 400; x++ {
			srcImg.Set(x, y, color.RGBA{R: uint8(x % 255), G: uint8(y % 255), B: 96, A: 255})
		}
	}
	var jpgBuf bytes.Buffer
	if err := jpeg.Encode(&jpgBuf, srcImg, &jpeg.Options{Quality: 85}); err != nil {
		t.Fatalf("encode jpeg failed: %v", err)
	}
	rawJpg := jpgBuf.Bytes()

	// Store original JPEG object via migrator
	rec1, err := mig.PutObject(context.Background(), bytes.NewReader(rawJpg), "image/jpeg", "cn", 1)
	if err != nil {
		t.Fatalf("PutObject failed: %v", err)
	}
	primaryHash := rec1.Hash

	// Case 1: PostgreSQL CHAR(64) padded empty hashes (64 spaces)
	blank64 := strings.Repeat(" ", 64)
	a1, err := appSvc.CommitAsset(album.CommitRequest{
		OwnerID:           alice.ID,
		MediaType:         album.MediaPhoto,
		MimeType:          "image/jpeg",
		OriginalFilename:  "padded.jpg",
		PrimaryObjectHash: primaryHash,
		ThumbSMHash:       blank64,
		ThumbMDHash:       blank64,
		PairedVideoHash:   blank64,
		SizeBytes:         int64(len(rawJpg)),
	})
	if err != nil {
		t.Fatalf("commit padded asset failed: %v", err)
	}
	if a1.ThumbSMHash != "" || a1.ThumbMDHash != "" || a1.PairedVideoHash != "" {
		t.Fatalf("expected trimmed empty hashes, got sm=%q md=%q paired=%q", a1.ThumbSMHash, a1.ThumbMDHash, a1.PairedVideoHash)
	}

	tResp, err := http.Get(fmt.Sprintf("%s/media/v1/assets/%d/thumb_sm?token=%s", srv.URL, a1.ID, lOut.Token))
	if err != nil || tResp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 thumb_sm fallback, got err=%v resp=%v", err, tResp)
	}
	thumbBytes, _ := io.ReadAll(tResp.Body)
	_ = tResp.Body.Close()
	if !bytes.HasPrefix(thumbBytes, []byte{0xFF, 0xD8}) {
		t.Fatalf("expected JPEG thumbnail bytes, got %d bytes prefix=%x", len(thumbBytes), thumbBytes[:min(4, len(thumbBytes))])
	}

	mResp, err := http.Get(fmt.Sprintf("%s/media/v1/assets/%d/motion?token=%s", srv.URL, a1.ID, lOut.Token))
	if err != nil {
		t.Fatalf("motion request failed: %v", err)
	}
	_ = mResp.Body.Close()
	if mResp.StatusCode != http.StatusNotFound {
		t.Fatalf("expected 404 when paired video hash empty, got %d", mResp.StatusCode)
	}

	// Case 2: Non-empty thumb_sm_hash whose object metadata is missing still falls back to on-demand thumbnail generation
	rawJpg2 := append(append([]byte{}, rawJpg...), 0x00)
	rec2, err := mig.PutObject(context.Background(), bytes.NewReader(rawJpg2), "image/jpeg", "cn", 1)
	if err != nil {
		t.Fatalf("PutObject2 failed: %v", err)
	}
	primaryHash2 := rec2.Hash

	a2, err := appSvc.CommitAsset(album.CommitRequest{
		OwnerID:           alice.ID,
		MediaType:         album.MediaPhoto,
		MimeType:          "image/jpeg",
		OriginalFilename:  "stale_thumb.jpg",
		PrimaryObjectHash: primaryHash2,
		ThumbSMHash:       "missing-thumb-object-hash",
		SizeBytes:         int64(len(rawJpg)),
	})
	if err != nil {
		t.Fatalf("commit a2 failed: %v", err)
	}
	tResp2, err := http.Get(fmt.Sprintf("%s/media/v1/assets/%d/thumb_sm?token=%s", srv.URL, a2.ID, lOut.Token))
	if err != nil || tResp2.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 thumb_sm fallback for missing thumb blob, got err=%v resp=%v", err, tResp2)
	}
	_ = tResp2.Body.Close()

	// Case 3: Video with thumb_sm_hash but empty thumb_md_hash falls back to thumb_sm on thumb_md request (not raw MP4)
	smThumb := []byte{0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4}
	smRec, err := mig.PutObject(context.Background(), bytes.NewReader(smThumb), "image/jpeg", "cn", 1)
	if err != nil {
		t.Fatalf("PutObject smThumb failed: %v", err)
	}
	vidRaw := []byte("fake-mp4-video-payload")
	vidRec, err := mig.PutObject(context.Background(), bytes.NewReader(vidRaw), "video/mp4", "cn", 1)
	if err != nil {
		t.Fatalf("PutObject video failed: %v", err)
	}
	vidWithSM, err := appSvc.CommitAsset(album.CommitRequest{
		OwnerID:           alice.ID,
		MediaType:         album.MediaVideo,
		MimeType:          "video/mp4",
		OriginalFilename:  "clip_with_sm.mp4",
		PrimaryObjectHash: vidRec.Hash,
		ThumbSMHash:       smRec.Hash,
		SizeBytes:         int64(len(vidRaw)),
	})
	if err != nil {
		t.Fatalf("commit video with sm failed: %v", err)
	}
	vMdResp, err := http.Get(fmt.Sprintf("%s/media/v1/assets/%d/thumb_md?token=%s", srv.URL, vidWithSM.ID, lOut.Token))
	if err != nil || vMdResp.StatusCode != http.StatusOK {
		t.Fatalf("expected 200 thumb_md->thumb_sm fallback for video, got err=%v resp=%v", err, vMdResp)
	}
	vMdBytes, _ := io.ReadAll(vMdResp.Body)
	_ = vMdResp.Body.Close()
	if !bytes.Equal(vMdBytes, smThumb) {
		t.Fatalf("expected thumb_sm bytes %x, got %x", smThumb, vMdBytes)
	}

	// Case 4: Video with NO thumbnails returns 404 on thumb_sm/thumb_md instead of streaming raw MP4
	vidRaw2 := []byte("fake-mp4-video-payload-no-thumb")
	vidRec2, err := mig.PutObject(context.Background(), bytes.NewReader(vidRaw2), "video/mp4", "cn", 1)
	if err != nil {
		t.Fatalf("PutObject video2 failed: %v", err)
	}
	vidNoThumb, err := appSvc.CommitAsset(album.CommitRequest{
		OwnerID:           alice.ID,
		MediaType:         album.MediaVideo,
		MimeType:          "video/mp4",
		OriginalFilename:  "clip_no_thumb.mp4",
		PrimaryObjectHash: vidRec2.Hash,
		SizeBytes:         int64(len(vidRaw2)),
	})
	if err != nil {
		t.Fatalf("commit video no thumb failed: %v", err)
	}
	vSmResp, err := http.Get(fmt.Sprintf("%s/media/v1/assets/%d/thumb_sm?token=%s", srv.URL, vidNoThumb.ID, lOut.Token))
	if err != nil {
		t.Fatalf("thumb_sm video request failed: %v", err)
	}
	_ = vSmResp.Body.Close()
	if vSmResp.StatusCode != http.StatusNotFound {
		t.Fatalf("expected 404 for video without thumbnail, got %d", vSmResp.StatusCode)
	}
}

func TestAuthRefreshEndpoint(t *testing.T) {
	appSvc := album.NewService()
	nodes := node.NewManager()
	invites := node.NewInviteManager()
	mig := migrator.NewService(nodes, scheduler.Config{DefaultMaxUsagePct: 85, MinFreeBytes: 0})
	srv := httptest.NewServer(NewRouterWithOptions(RouterOptions{
		Nodes:       nodes,
		Invites:     invites,
		Migrator:    mig,
		App:         appSvc,
		RequireAuth: true,
	}))
	defer srv.Close()

	_, alice, err := appSvc.EnsureInitialAdmin("alice-refresh", "secret123", album.DefaultUserQuotaBytes)
	if err != nil {
		t.Fatalf("EnsureInitialAdmin failed: %v", err)
	}

	// Unauthenticated refresh -> 401
	unauthResp, err := http.Post(srv.URL+"/app/v1/auth/refresh", "application/json", nil)
	if err != nil {
		t.Fatalf("unauth refresh failed: %v", err)
	}
	_ = unauthResp.Body.Close()
	if unauthResp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("expected 401 for unauth refresh, got %d", unauthResp.StatusCode)
	}

	// Login -> obtain initial token
	lResp, err := http.Post(srv.URL+"/app/v1/auth/login", "application/json",
		strings.NewReader(`{"username":"alice-refresh","password":"secret123","device_id":"flutter-android"}`))
	if err != nil || lResp.StatusCode != http.StatusOK {
		t.Fatalf("login failed: err=%v resp=%v", err, lResp)
	}
	var lOut struct {
		Token string `json:"token"`
	}
	_ = json.NewDecoder(lResp.Body).Decode(&lOut)
	_ = lResp.Body.Close()

	// Authenticated refresh -> returns fresh token usable for protected endpoints
	req, _ := http.NewRequest(http.MethodPost, srv.URL+"/app/v1/auth/refresh", nil)
	req.Header.Set("Authorization", "Bearer "+lOut.Token)
	rResp, err := http.DefaultClient.Do(req)
	if err != nil || rResp.StatusCode != http.StatusOK {
		t.Fatalf("refresh failed: err=%v resp=%v", err, rResp)
	}
	var rOut struct {
		Token string `json:"token"`
		User  struct {
			ID int64 `json:"id"`
		} `json:"user"`
	}
	_ = json.NewDecoder(rResp.Body).Decode(&rOut)
	_ = rResp.Body.Close()
	if rOut.Token == "" || rOut.User.ID != alice.ID {
		t.Fatalf("unexpected refresh response: %+v", rOut)
	}

	meReq, _ := http.NewRequest(http.MethodGet, srv.URL+"/app/v1/auth/me", nil)
	meReq.Header.Set("Authorization", "Bearer "+rOut.Token)
	meResp, err := http.DefaultClient.Do(meReq)
	if err != nil || meResp.StatusCode != http.StatusOK {
		t.Fatalf("refreshed token failed /auth/me: err=%v resp=%v", err, meResp)
	}
	_ = meResp.Body.Close()
}

func TestRouterClientLogUploadAndAdminRead(t *testing.T) {
	appSvc := album.NewService()
	nodes := node.NewManager()
	invites := node.NewInviteManager()
	mig := migrator.NewService(nodes, scheduler.Config{DefaultMaxUsagePct: 85, MinFreeBytes: 0})
	_, admin, err := appSvc.EnsureInitialAdmin("admin-logs", "secret123", album.DefaultAdminQuotaBytes)
	if err != nil {
		t.Fatalf("create admin: %v", err)
	}
	user, err := appSvc.CreateUserWithAuth("user-logs", "secret123", "user", 0)
	if err != nil {
		t.Fatalf("create user: %v", err)
	}
	handler := NewRouterWithOptions(RouterOptions{
		Nodes:       nodes,
		Migrator:    mig,
		Invites:     invites,
		App:         appSvc,
		RequireAuth: true,
	})
	srv := httptest.NewServer(handler)
	defer srv.Close()

	login := func(username string) string {
		resp, err := http.Post(srv.URL+"/app/v1/auth/login", "application/json",
			strings.NewReader(fmt.Sprintf(`{"username":%q,"password":"secret123"}`, username)))
		if err != nil || resp.StatusCode != http.StatusOK {
			t.Fatalf("login %s failed: err=%v resp=%v", username, err, resp)
		}
		defer resp.Body.Close()
		var out struct {
			Token string `json:"token"`
		}
		_ = json.NewDecoder(resp.Body).Decode(&out)
		return out.Token
	}

	userTok := login(user.Username)
	adminTok := login(admin.Username)

	// Upload client logs as normal user
	upReq, _ := http.NewRequest(http.MethodPost, srv.URL+"/app/v1/logs", strings.NewReader(`{
		"app_version":"1.0.58+dev",
		"platform":"android",
		"device_model":"HONOR Test",
		"os_version":"Android 15",
		"reason":"download_trace",
		"summary":"save target=DCIM/Camera",
		"logs":["line 1: detected=DCIM/Camera", "Authorization: Bearer should-strip", "line 2: actual=DCIM/Camera/"]
	}`))
	upReq.Header.Set("Authorization", "Bearer "+userTok)
	upReq.Header.Set("Content-Type", "application/json")
	upResp, err := http.DefaultClient.Do(upReq)
	if err != nil || upResp.StatusCode != http.StatusCreated {
		t.Fatalf("upload logs failed: err=%v resp=%v", err, upResp)
	}
	var upOut struct {
		OK            bool `json:"ok"`
		AcceptedLines int  `json:"accepted_lines"`
	}
	_ = json.NewDecoder(upResp.Body).Decode(&upOut)
	_ = upResp.Body.Close()
	if !upOut.OK || upOut.AcceptedLines != 2 {
		t.Fatalf("unexpected upload response (expected sensitive line stripped -> 2 lines): %+v", upOut)
	}

	// Normal user should be forbidden from admin log listing
	uGetReq, _ := http.NewRequest(http.MethodGet, srv.URL+"/api/v1/admin/app/logs", nil)
	uGetReq.Header.Set("Authorization", "Bearer "+userTok)
	uGetResp, _ := http.DefaultClient.Do(uGetReq)
	_ = uGetResp.Body.Close()
	if uGetResp.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 for non-admin reading logs, got %d", uGetResp.StatusCode)
	}

	// Admin can read uploaded client logs
	aGetReq, _ := http.NewRequest(http.MethodGet, srv.URL+"/api/v1/admin/app/logs?limit=10", nil)
	aGetReq.Header.Set("Authorization", "Bearer "+adminTok)
	aGetResp, err := http.DefaultClient.Do(aGetReq)
	if err != nil || aGetResp.StatusCode != http.StatusOK {
		t.Fatalf("admin read logs failed: err=%v resp=%v", err, aGetResp)
	}
	defer aGetResp.Body.Close()
	var listOut struct {
		Count int `json:"count"`
		Logs  []struct {
			UserID      int64    `json:"user_id"`
			DeviceModel string   `json:"device_model"`
			Reason      string   `json:"reason"`
			Logs        []string `json:"logs"`
		} `json:"logs"`
	}
	_ = json.NewDecoder(aGetResp.Body).Decode(&listOut)
	if listOut.Count != 1 || listOut.Logs[0].UserID != user.ID || listOut.Logs[0].DeviceModel != "HONOR Test" || len(listOut.Logs[0].Logs) != 2 {
		t.Fatalf("unexpected admin log list: %+v", listOut)
	}
}

func TestRestorePersistedCloudStorages(t *testing.T) {
	cfgMgr := config.NewManager("test-master-key-32-bytes-long!!", nil)
	nodes := node.NewManager()
	svc := migrator.NewService(nodes, scheduler.Config{DefaultMaxUsagePct: 85})

	if _, err := cfgMgr.SaveCredential(
		"my-oss",
		"ALIYUN_OSS",
		"oss-cn-guangzhou.aliyuncs.com",
		"cn-guangzhou",
		"demo-bucket",
		"LTAI5tDemoKey",
		"DemoSecretValue",
	); err != nil {
		t.Fatalf("SaveCredential failed: %v", err)
	}
	cfgMgr.SetConfig("external_storage.quota_bytes.oss-demo-bucket", "5368709120", "int64", "quota")

	restored := RestorePersistedCloudStorages(cfgMgr, nodes, svc)
	if restored != 1 {
		t.Fatalf("expected 1 restored storage, got %d", restored)
	}
	n, err := nodes.Get("oss-demo-bucket")
	if err != nil {
		t.Fatalf("expected oss-demo-bucket node registered: %v", err)
	}
	if n.TotalBytes != 5368709120 || n.DriverType != "ALIYUN_OSS" {
		t.Fatalf("unexpected restored node: %+v", n)
	}
}

func TestRouterCityFootprintsEndpoint(t *testing.T) {
	appSvc := album.NewService()
	nodes := node.NewManager()
	invites := node.NewInviteManager()
	mig := migrator.NewService(nodes, scheduler.Config{DefaultMaxUsagePct: 85})
	_, alice, err := appSvc.EnsureInitialAdmin("alice-fp", "pass1234", album.DefaultUserQuotaBytes)
	if err != nil {
		t.Fatalf("EnsureInitialAdmin: %v", err)
	}

	commitLoc := func(name, loc string, lat, lng float64) {
		if _, err := appSvc.CommitAsset(album.CommitRequest{
			OwnerID:           alice.ID,
			MediaType:         album.MediaPhoto,
			MimeType:          "image/jpeg",
			OriginalFilename:  name,
			PrimaryObjectHash: "hash-" + name,
			SizeBytes:         1024,
			Location:          loc,
			Latitude:          &lat,
			Longitude:         &lng,
		}); err != nil {
			t.Fatalf("CommitAsset %s: %v", name, err)
		}
	}

	// 2 photos in Guangzhou (with coord suffix), 1 in Beijing, 1 in Tokyo
	commitLoc("gz1.jpg", "中国 · 广州市 (23.1291°N, 113.2644°E)", 23.1291, 113.2644)
	commitLoc("gz2.jpg", "中国 · 广州市", 23.13, 113.26)
	commitLoc("bj1.jpg", "中国 · 北京市", 39.9042, 116.4074)
	commitLoc("jp1.jpg", "日本 · 东京", 35.6762, 139.6503)

	handler := NewRouterWithOptions(RouterOptions{
		Nodes:       nodes,
		Invites:     invites,
		Migrator:    mig,
		App:         appSvc,
		RequireAuth: false,
	})
	srv := httptest.NewServer(handler)
	defer srv.Close()

	// Default country -> CN
	resp, err := http.Get(fmt.Sprintf("%s/app/v1/albums/footprints?user_id=%d", srv.URL, alice.ID))
	if err != nil || resp.StatusCode != http.StatusOK {
		t.Fatalf("footprints CN failed: err=%v resp=%v", err, resp)
	}
	var cnOut footprintResponse
	_ = json.NewDecoder(resp.Body).Decode(&cnOut)
	_ = resp.Body.Close()

	if cnOut.Country != "CN" || cnOut.VisitedCities != 2 || cnOut.TotalPhotos != 3 {
		t.Fatalf("unexpected CN summary: %+v", cnOut)
	}
	if len(cnOut.Cities) != 2 || cnOut.Cities[0].City != "广州市" || cnOut.Cities[0].Count != 2 {
		t.Fatalf("expected 广州市 first with 2 photos, got %+v", cnOut.Cities)
	}
	if cnOut.VisitedPct <= 0 || cnOut.TotalCities < 30 {
		t.Fatalf("unexpected percentage/total: pct=%v total=%d", cnOut.VisitedPct, cnOut.TotalCities)
	}

	// Switch country -> JP
	jpResp, err := http.Get(fmt.Sprintf("%s/app/v1/albums/footprints?user_id=%d&country=JP", srv.URL, alice.ID))
	if err != nil || jpResp.StatusCode != http.StatusOK {
		t.Fatalf("footprints JP failed: err=%v resp=%v", err, jpResp)
	}
	var jpOut footprintResponse
	_ = json.NewDecoder(jpResp.Body).Decode(&jpOut)
	_ = jpResp.Body.Close()
	if jpOut.Country != "JP" || jpOut.VisitedCities != 1 || jpOut.TotalPhotos != 1 || jpOut.Cities[0].City != "东京" {
		t.Fatalf("unexpected JP footprints: %+v", jpOut)
	}
}

func TestRouterPrivateAlbumFlow(t *testing.T) {
	appSvc := album.NewService()
	_, alice, _ := appSvc.EnsureInitialAdmin("alice-priv", "pass-priv", album.DefaultUserQuotaBytes)
	r := NewRouterWithOptions(RouterOptions{
		App:         appSvc,
		RequireAuth: true,
	})
	srv := httptest.NewServer(r)
	defer srv.Close()

	// Login
	loginBody, _ := json.Marshal(map[string]any{"username": "alice-priv", "password": "pass-priv"})
	lResp, err := http.Post(srv.URL+"/app/v1/auth/login", "application/json", bytes.NewReader(loginBody))
	if err != nil || lResp.StatusCode != http.StatusOK {
		t.Fatalf("login failed: err=%v resp=%v", err, lResp)
	}
	var lOut struct {
		Token string `json:"token"`
	}
	_ = json.NewDecoder(lResp.Body).Decode(&lOut)
	_ = lResp.Body.Close()

	authDo := func(method, path string, payload any, privTok string) (*http.Response, error) {
		var body io.Reader
		if payload != nil {
			b, _ := json.Marshal(payload)
			body = bytes.NewReader(b)
		}
		req, _ := http.NewRequest(method, srv.URL+path, body)
		req.Header.Set("Authorization", "Bearer "+lOut.Token)
		if payload != nil {
			req.Header.Set("Content-Type", "application/json")
		}
		if privTok != "" {
			req.Header.Set("X-Private-Token", privTok)
		}
		return http.DefaultClient.Do(req)
	}

	// Commit one asset
	cResp, err := authDo(http.MethodPost, "/app/v1/backup/commit", map[string]any{
		"owner_id":            alice.ID,
		"media_type":          "photo",
		"mime_type":           "image/jpeg",
		"original_filename":   "secret.jpg",
		"primary_object_hash": "hash-priv-1",
		"size_bytes":          512,
	}, "")
	if err != nil || cResp.StatusCode != http.StatusCreated {
		t.Fatalf("commit failed: err=%v resp=%v", err, cResp)
	}
	var committed album.MediaAsset
	_ = json.NewDecoder(cResp.Body).Decode(&committed)
	_ = cResp.Body.Close()

	// Set private PIN
	pResp, err := authDo(http.MethodPost, "/app/v1/albums/private/pin", map[string]any{"pin": "2468"}, "")
	if err != nil || pResp.StatusCode != http.StatusOK {
		t.Fatalf("set pin failed: err=%v resp=%v", err, pResp)
	}
	_ = pResp.Body.Close()

	// Move asset into private album
	mResp, err := authDo(http.MethodPost, "/app/v1/albums/private/assets", map[string]any{
		"asset_ids":  []int64{committed.ID},
		"is_private": true,
	}, "")
	if err != nil || mResp.StatusCode != http.StatusOK {
		t.Fatalf("move private failed: err=%v resp=%v", err, mResp)
	}
	_ = mResp.Body.Close()

	// Normal sync must exclude private asset
	sResp, _ := authDo(http.MethodGet, fmt.Sprintf("/app/v1/albums/sync?user_id=%d", alice.ID), nil, "")
	var sOut struct {
		Assets []album.MediaAsset `json:"assets"`
	}
	_ = json.NewDecoder(sResp.Body).Decode(&sOut)
	_ = sResp.Body.Close()
	if len(sOut.Assets) != 0 {
		t.Fatalf("expected 0 public assets after moving to private, got %d", len(sOut.Assets))
	}

	// Private assets without token must return 403
	noTokResp, _ := authDo(http.MethodGet, "/app/v1/albums/private/assets", nil, "")
	_ = noTokResp.Body.Close()
	if noTokResp.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 without private token, got %d", noTokResp.StatusCode)
	}

	// Direct asset metadata & media fetch without private token must also return 403
	metaLockedResp, _ := authDo(http.MethodGet, fmt.Sprintf("/app/v1/assets/%d", committed.ID), nil, "")
	_ = metaLockedResp.Body.Close()
	if metaLockedResp.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 for locked private asset metadata, got %d", metaLockedResp.StatusCode)
	}
        mediaLockedResp, _ := authDo(http.MethodGet, fmt.Sprintf("/media/v1/assets/%d/thumb_sm", committed.ID), nil, "")
        _ = mediaLockedResp.Body.Close()
        if mediaLockedResp.StatusCode != http.StatusForbidden {
                t.Fatalf("expected 403 for locked private media, got %d", mediaLockedResp.StatusCode)
        }
        deleteLockedResp, _ := authDo(http.MethodPost, "/app/v1/assets/batch-delete", map[string]any{"actor_id": alice.ID, "asset_ids": []int64{committed.ID}}, "")
        _ = deleteLockedResp.Body.Close()
        if deleteLockedResp.StatusCode != http.StatusForbidden {
                t.Fatalf("expected 403 for deleting locked private asset, got %d", deleteLockedResp.StatusCode)
        }

	// Sharing private asset to a group must be blocked
	grp, err := appSvc.CreateGroup(alice.ID, "family")
	if err != nil {
		t.Fatalf("CreateGroup failed: %v", err)
	}
	if sharedCnt, err := appSvc.ShareAssetsToGroup(alice.ID, grp.ID, []int64{committed.ID}); err != nil || sharedCnt != 0 {
		t.Fatalf("expected 0 shared assets for private photo, got count=%d err=%v", sharedCnt, err)
	}

	// Wrong PIN must return 403
	badUnlock, _ := authDo(http.MethodPost, "/app/v1/albums/private/unlock", map[string]any{"pin": "0000"}, "")
	_ = badUnlock.Body.Close()
	if badUnlock.StatusCode != http.StatusForbidden {
		t.Fatalf("expected 403 for wrong pin, got %d", badUnlock.StatusCode)
	}

	// Correct PIN unlocks and lists the private asset
	okUnlock, _ := authDo(http.MethodPost, "/app/v1/albums/private/unlock", map[string]any{"pin": "2468"}, "")
	var uOut struct {
		PrivateToken string `json:"private_token"`
	}
	_ = json.NewDecoder(okUnlock.Body).Decode(&uOut)
	_ = okUnlock.Body.Close()
	if okUnlock.StatusCode != http.StatusOK || uOut.PrivateToken == "" {
		t.Fatalf("unlock failed: status=%d token=%q", okUnlock.StatusCode, uOut.PrivateToken)
	}

	listResp, _ := authDo(http.MethodGet, "/app/v1/albums/private/assets", nil, uOut.PrivateToken)
	var listOut struct {
		Assets []album.MediaAsset `json:"assets"`
	}
	_ = json.NewDecoder(listResp.Body).Decode(&listOut)
	_ = listResp.Body.Close()
	if listResp.StatusCode != http.StatusOK || len(listOut.Assets) != 1 || listOut.Assets[0].ID != committed.ID {
		t.Fatalf("expected 1 private asset after unlock, got status=%d len=%d", listResp.StatusCode, len(listOut.Assets))
	}

        // Unlocked metadata fetch with X-Private-Token must succeed
        metaUnlockedResp, _ := authDo(http.MethodGet, fmt.Sprintf("/app/v1/assets/%d", committed.ID), nil, uOut.PrivateToken)
        _ = metaUnlockedResp.Body.Close()
        if metaUnlockedResp.StatusCode != http.StatusOK {
                t.Fatalf("expected 200 for unlocked private asset metadata, got %d", metaUnlockedResp.StatusCode)
        }

        // Unlocked delete with X-Private-Token must remove the private asset
        deleteUnlockedResp, _ := authDo(http.MethodPost, "/app/v1/assets/batch-delete", map[string]any{"actor_id": alice.ID, "asset_ids": []int64{committed.ID}}, uOut.PrivateToken)
        _ = deleteUnlockedResp.Body.Close()
        if deleteUnlockedResp.StatusCode != http.StatusOK {
                t.Fatalf("expected 200 for unlocked private asset delete, got %d", deleteUnlockedResp.StatusCode)
        }
        afterDeleteResp, _ := authDo(http.MethodGet, "/app/v1/albums/private/assets", nil, uOut.PrivateToken)
        var afterDeleteOut struct {
                Assets []album.MediaAsset `json:"assets"`
        }
        _ = json.NewDecoder(afterDeleteResp.Body).Decode(&afterDeleteOut)
        _ = afterDeleteResp.Body.Close()
        if len(afterDeleteOut.Assets) != 0 {
                t.Fatalf("expected 0 private assets after unlocked delete, got %d", len(afterDeleteOut.Assets))
        }
}
