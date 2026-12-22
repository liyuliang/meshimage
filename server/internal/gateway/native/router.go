package native

import (
	"bytes"
	"context"
	"embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/liyuliang/meshimage/server/internal/app/album"
	"github.com/liyuliang/meshimage/server/internal/app/auth"
	"github.com/liyuliang/meshimage/server/internal/control/config"
	"github.com/liyuliang/meshimage/server/internal/control/migrator"
	"github.com/liyuliang/meshimage/server/internal/control/node"
	"github.com/liyuliang/meshimage/server/internal/control/scheduler"
	"github.com/liyuliang/meshimage/server/internal/driver"
	"github.com/liyuliang/meshimage/server/internal/driver/aliyunoss"
	"github.com/liyuliang/meshimage/server/internal/driver/awss3"
	"github.com/liyuliang/meshimage/server/internal/gateway/ossadapter"
	"github.com/liyuliang/meshimage/server/internal/gateway/s3adapter"
)

//go:embed ui/*.html ui/china_cities.json
var uiFS embed.FS

// RouterOptions configures the native HTTP gateway.
type RouterOptions struct {
	Nodes       *node.Manager
	Migrator    *migrator.Service
	Invites     *node.InviteManager
	App         *album.Service
	Config      *config.Manager
	RequireAuth bool
}

// NewRouter builds the HTTP handler for the native REST gateway, node management, and album app endpoints.
func NewRouter(nodes *node.Manager, svc *migrator.Service, invites *node.InviteManager, apps ...*album.Service) http.Handler {
	var appSvc *album.Service
	if len(apps) > 0 && apps[0] != nil {
		appSvc = apps[0]
	}
	return NewRouterWithOptions(RouterOptions{
		Nodes:    nodes,
		Migrator: svc,
		Invites:  invites,
		App:      appSvc,
	})
}

// NewRouterWithConfig builds the HTTP handler with an explicit config/credential manager for external OSS/S3 management.
func NewRouterWithConfig(nodes *node.Manager, svc *migrator.Service, invites *node.InviteManager, appSvc *album.Service, cfgMgr *config.Manager) http.Handler {
	return NewRouterWithOptions(RouterOptions{
		Nodes:    nodes,
		Migrator: svc,
		Invites:  invites,
		App:      appSvc,
		Config:   cfgMgr,
	})
}

// NewRouterWithOptions builds the HTTP handler for meshimage-admin (:8080) with full options including strict auth enforcement.
func NewRouterWithOptions(opts RouterOptions) http.Handler {
	return newGatewayRouter(opts, false)
}

// NewMyPhotoRouter builds the HTTP handler for the dedicated MyPhoto user web port (e.g. :8081).
func NewMyPhotoRouter(opts RouterOptions) http.Handler {
	return newGatewayRouter(opts, true)
}

func newGatewayRouter(opts RouterOptions, isMyPhoto bool) http.Handler {
	nodes := opts.Nodes
	svc := opts.Migrator
	invites := opts.Invites
	appSvc := opts.App
	cfgMgr := opts.Config

	mux := http.NewServeMux()
	if invites == nil {
		invites = node.NewInviteManager()
	}
	if appSvc == nil {
		appSvc = album.NewService()
	}
	if cfgMgr == nil {
		cfgMgr = config.NewManager("", nil)
	}

	serveUI := func(file string) http.HandlerFunc {
		return func(w http.ResponseWriter, _ *http.Request) {
			data, err := uiFS.ReadFile(file)
			if err != nil {
				http.Error(w, err.Error(), http.StatusInternalServerError)
				return
			}
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write(data)
		}
	}

	if isMyPhoto {
		mux.HandleFunc("GET /{$}", serveUI("ui/myphoto.html"))
	} else {
		mux.HandleFunc("GET /{$}", serveUI("ui/index.html"))
		mux.HandleFunc("GET /objects", serveUI("ui/objects.html"))
	}

	type authUserCtxKey struct{}
	withAuthUser := func(ctx context.Context, u *album.User) context.Context {
		return context.WithValue(ctx, authUserCtxKey{}, u)
	}
	authUserFromCtx := func(ctx context.Context) (*album.User, bool) {
		u, ok := ctx.Value(authUserCtxKey{}).(*album.User)
		return u, ok && u != nil
	}
	requireAdmin := func(w http.ResponseWriter, r *http.Request) bool {
		if !opts.RequireAuth {
			return true
		}
		u, ok := authUserFromCtx(r.Context())
		if !ok {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "authentication required"})
			return false
		}
		if u.Role != "admin" {
			writeJSON(w, http.StatusForbidden, map[string]string{"error": "admin permission required"})
			return false
		}
		return true
	}
	resolveActorID := func(r *http.Request, fallback int64) int64 {
		if opts.RequireAuth {
			if u, ok := authUserFromCtx(r.Context()); ok {
				return u.ID
			}
		}
		return fallback
	}
	isDirectTransferNode := func(nid string) bool {
		return cfgMgr.GetString("external_storage.direct_transfer."+nid) == "true"
	}
	setDirectTransferNode := func(nid string, direct bool) {
		val := "false"
		if direct {
			val = "true"
		}
		cfgMgr.SetConfig("external_storage.direct_transfer."+nid, val, "bool", "External storage direct transfer mode")
	}
	directTransferNodesMap := func() map[string]bool {
		m := make(map[string]bool)
		for _, n := range nodes.List() {
			if isDirectTransferNode(n.ID) {
				m[n.ID] = true
			}
		}
		return m
	}

	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})

	// Control plane: invite generation & invite-gated node registration
	mux.HandleFunc("POST /api/v1/nodes/invites", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		var req node.CreateInviteRequest
		if r.Body != nil && r.ContentLength != 0 {
			if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
				writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
				return
			}
		}
		baseURL := strings.TrimRight(os.Getenv("MESHIMAGE_PUBLIC_URL"), "/")
		if baseURL == "" {
			scheme := "http"
			if r.TLS != nil {
				scheme = "https"
			}
			baseURL = scheme + "://" + r.Host
		}
		inv, err := invites.Create(baseURL, req)
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusCreated, inv)
	})

	handleJoin := func(w http.ResponseWriter, r *http.Request) {
		token := r.URL.Query().Get("token")
		if token == "" {
			token = r.Header.Get("X-Invite-Token")
		}
		if token == "" {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "invite token is required"})
			return
		}

		var req node.Node
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if req.ID == "" {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "node id is required"})
			return
		}

		inv, err := invites.Consume(token)
		if err != nil {
			writeJSON(w, http.StatusForbidden, map[string]string{"error": err.Error()})
			return
		}
		if req.Region == "" && inv.Region != "" {
			req.Region = inv.Region
		}
		if req.Zone == "" && inv.Zone != "" {
			req.Zone = inv.Zone
		}
		if req.RoleMode == "" && inv.RoleMode != "" {
			req.RoleMode = inv.RoleMode
		}

		registered := nodes.Register(req)
		writeJSON(w, http.StatusCreated, registered)
	}

	mux.HandleFunc("POST /api/v1/nodes/join", handleJoin)
	mux.HandleFunc("POST /api/v1/nodes/register", handleJoin)

	mux.HandleFunc("GET /api/v1/nodes", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"nodes": nodes.List()})
	})

	mux.HandleFunc("POST /api/v1/nodes/{id}/heartbeat", func(w http.ResponseWriter, r *http.Request) {
		var hb node.HeartbeatPayload
		if err := json.NewDecoder(r.Body).Decode(&hb); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		updated, err := nodes.Heartbeat(r.PathValue("id"), hb)
		if err != nil {
			status := http.StatusInternalServerError
			if errors.Is(err, node.ErrNotFound) {
				status = http.StatusNotFound
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, updated)
	})

	mux.HandleFunc("POST /api/v1/nodes/{id}/decommission/evaluate", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		report, err := svc.EvaluateDecommission(r.PathValue("id"))
		if err != nil {
			status := http.StatusInternalServerError
			if errors.Is(err, node.ErrNotFound) {
				status = http.StatusNotFound
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, report)
	})

	mux.HandleFunc("POST /api/v1/nodes/{id}/decommission/start", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		report, err := svc.DecommissionNode(r.Context(), r.PathValue("id"))
		if err != nil {
			status := http.StatusInternalServerError
			switch {
			case errors.Is(err, node.ErrNotFound):
				status = http.StatusNotFound
			case errors.Is(err, migrator.ErrDecommissionBlocked):
				status = http.StatusConflict
			}
			writeJSON(w, status, map[string]any{"error": err.Error(), "report": report})
			return
		}
		writeJSON(w, http.StatusOK, report)
	})

	mux.HandleFunc("DELETE /api/v1/nodes/{id}", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		err := nodes.Remove(r.PathValue("id"))
		if err != nil {
			status := http.StatusInternalServerError
			switch {
			case errors.Is(err, node.ErrNotFound):
				status = http.StatusNotFound
			case errors.Is(err, node.ErrCannotRemoveNode):
				status = http.StatusConflict
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		w.WriteHeader(http.StatusNoContent)
	})

	mux.HandleFunc("POST /api/v1/cluster/reconcile", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		res, err := svc.ReconcileReplicas(r.Context())
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, res)
	})

	// Data plane gateway: object upload, listing & region-aware download
	mux.HandleFunc("GET /api/v1/objects", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"objects": svc.ListObjects()})
	})

	mux.HandleFunc("PUT /api/v1/objects", func(w http.ResponseWriter, r *http.Request) {
		// MeshImage base layer reads generic storage placement hints from transport headers/query,
		// with optional MyPhoto user affinity injected only at the gateway boundary.
		pinnedNodeID := strings.TrimSpace(r.Header.Get("X-Storage-Node-ID"))
		ownerNS := ""
		if u, ok := authUserFromCtx(r.Context()); ok {
			if pinnedNodeID == "" && u.PinnedStorageID != "" {
				pinnedNodeID = u.PinnedStorageID
			}
			ownerNS = album.UserNamespace(u.ID)
		}
		folder := objectFolderForVariant(r.URL.Query().Get("variant"))
		if pinnedNodeID != "" {
			rec, err := svc.PutObjectToNodeInNamespace(r.Context(), ownerNS, folder, r.Body, r.Header.Get("Content-Type"), pinnedNodeID)
			if err != nil {
				writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
				return
			}
			writeJSON(w, http.StatusCreated, rec)
			return
		}
		replicas := 2
		if raw := r.URL.Query().Get("replicas"); raw != "" {
			if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
				replicas = parsed
			}
		}
		region := strings.TrimSpace(r.URL.Query().Get("region"))
		if region == "" {
			region = strings.TrimSpace(r.Header.Get("X-Storage-Region"))
		}
		if region == "" {
			if u, ok := authUserFromCtx(r.Context()); ok && u.LastLoginRegion != "" && u.LastLoginRegion != "local-lan" && u.LastLoginRegion != "public-unknown" {
				region = u.LastLoginRegion
			}
		}
		rec, err := svc.PutObjectInNamespace(r.Context(), ownerNS, folder, r.Body, r.Header.Get("Content-Type"), region, replicas)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusCreated, rec)
	})

	mux.HandleFunc("GET /api/v1/objects/{hash}", func(w http.ResponseWriter, r *http.Request) {
		serveObjectWithRange(w, r, svc, "", migrator.ObjectFolderOriginals, r.PathValue("hash"), r.URL.Query().Get("region"))
	})

	// App plane: users, groups, backup, delta sync, similar clustering, delete & archive restore
	mux.HandleFunc("POST /app/v1/auth/users", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		var req struct {
			Username   string `json:"username"`
			QuotaBytes int64  `json:"quota_bytes"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		u, err := appSvc.CreateUser(req.Username, req.QuotaBytes)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusCreated, u)
	})

	// Admin user management: list, create, update quota, update role
	mux.HandleFunc("GET /api/v1/admin/users", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"users": appSvc.ListUsers()})
	})

	mux.HandleFunc("POST /api/v1/admin/users", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		var req struct {
			Username        string `json:"username"`
			Password        string `json:"password"`
			Role            string `json:"role"`
			Tier            string `json:"tier"`
			PinnedStorageID string `json:"pinned_storage_id"`
			QuotaBytes      int64  `json:"quota_bytes"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if req.PinnedStorageID != "" {
			if _, err := nodes.Get(req.PinnedStorageID); err != nil {
				writeJSON(w, http.StatusBadRequest, map[string]string{"error": "pinned_storage_id not found: " + req.PinnedStorageID})
				return
			}
		}
		u, err := appSvc.CreateUserWithAuth(strings.TrimSpace(req.Username), req.Password, req.Role, req.QuotaBytes)
		if err != nil {
			status := http.StatusBadRequest
			if errors.Is(err, album.ErrAlreadyExists) {
				status = http.StatusConflict
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		if req.Tier != "" {
			if updated, err := appSvc.UpdateUserTier(u.ID, req.Tier); err == nil {
				u = updated
			}
		}
		if req.PinnedStorageID != "" {
			if updated, err := appSvc.UpdateUserPinnedStorage(u.ID, req.PinnedStorageID); err == nil {
				u = updated
			}
		}
		writeJSON(w, http.StatusCreated, u)
	})

	mux.HandleFunc("PUT /api/v1/admin/users/{id}/quota", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		uid, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		var req struct {
			QuotaBytes int64 `json:"quota_bytes"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		u, err := appSvc.UpdateUserQuota(uid, req.QuotaBytes)
		if err != nil {
			status := http.StatusBadRequest
			if errors.Is(err, album.ErrNotFound) {
				status = http.StatusNotFound
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, u)
	})

	mux.HandleFunc("PUT /api/v1/admin/users/{id}/role", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		uid, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		var req struct {
			Role string `json:"role"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		u, err := appSvc.UpdateUserRole(uid, req.Role)
		if err != nil {
			status := http.StatusBadRequest
			if errors.Is(err, album.ErrNotFound) {
				status = http.StatusNotFound
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, u)
	})

	mux.HandleFunc("PUT /api/v1/admin/users/{id}/tier", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		uid, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		var req struct {
			Tier string `json:"tier"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		u, err := appSvc.UpdateUserTier(uid, req.Tier)
		if err != nil {
			status := http.StatusBadRequest
			if errors.Is(err, album.ErrNotFound) {
				status = http.StatusNotFound
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, u)
	})

	mux.HandleFunc("PUT /api/v1/admin/users/{id}/storage", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		uid, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		var req struct {
			PinnedStorageID string `json:"pinned_storage_id"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if req.PinnedStorageID != "" {
			if _, err := nodes.Get(req.PinnedStorageID); err != nil {
				writeJSON(w, http.StatusBadRequest, map[string]string{"error": "storage node not found: " + req.PinnedStorageID})
				return
			}
		}
		u, err := appSvc.UpdateUserPinnedStorage(uid, req.PinnedStorageID)
		if err != nil {
			status := http.StatusBadRequest
			if errors.Is(err, album.ErrNotFound) {
				status = http.StatusNotFound
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, u)
	})

	mux.HandleFunc("POST /app/v1/groups", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			CreatorID int64  `json:"creator_id"`
			Name      string `json:"name"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		g, err := appSvc.CreateGroup(req.CreatorID, req.Name)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusCreated, g)
	})

	mux.HandleFunc("POST /app/v1/groups/{id}/members", func(w http.ResponseWriter, r *http.Request) {
		gid, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		var req struct {
			UserID     int64           `json:"user_id"`
			Role       album.GroupRole `json:"role"`
			CanRestore bool            `json:"can_restore"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if err := appSvc.AddGroupMember(gid, req.UserID, req.Role, req.CanRestore); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})

	mux.HandleFunc("POST /app/v1/groups/{id}/shares", func(w http.ResponseWriter, r *http.Request) {
		gid, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		var req struct {
			ActorID  int64   `json:"actor_id"`
			AssetIDs []int64 `json:"asset_ids"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		cnt, err := appSvc.ShareAssetsToGroup(req.ActorID, gid, req.AssetIDs)
		if err != nil {
			status := http.StatusBadRequest
			if errors.Is(err, album.ErrPermissionDenied) {
				status = http.StatusForbidden
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]int{"shared_count": cnt})
	})

	mux.HandleFunc("POST /app/v1/backup/batch-check", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			ActorID int64    `json:"actor_id"`
			Hashes  []string `json:"hashes"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		actorID := resolveActorID(r, req.ActorID)
		if actorID > 0 {
			writeJSON(w, http.StatusOK, map[string]any{"existing": appSvc.BatchCheckForUser(actorID, req.Hashes)})
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"existing": appSvc.BatchCheck(req.Hashes)})
	})

	mux.HandleFunc("POST /app/v1/backup/commit", func(w http.ResponseWriter, r *http.Request) {
		var raw map[string]any
		if err := json.NewDecoder(r.Body).Decode(&raw); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if _, ok := raw["owner_id"]; !ok {
			if uid, ok := raw["user_id"]; ok {
				raw["owner_id"] = uid
			}
		}
		if _, ok := raw["captured_at"]; !ok {
			if cat, ok := raw["created_at"]; ok {
				raw["captured_at"] = cat
			}
		}
		if exifObj, ok := raw["exif_json"].(map[string]any); ok {
			if eb, err := json.Marshal(exifObj); err == nil {
				raw["exif_json"] = string(eb)
			}
		}
		b, _ := json.Marshal(raw)
		var req album.CommitRequest
		if err := json.Unmarshal(b, &req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		req.OwnerID = resolveActorID(r, req.OwnerID)
		ownerNS := album.UserNamespace(req.OwnerID)
		if storageNodeID, _ := raw["storage_node_id"].(string); storageNodeID != "" && req.PrimaryObjectHash != "" {
			if _, regErr := svc.RegisterExternalObjectInNamespace(r.Context(), ownerNS, migrator.ObjectFolderOriginals, req.PrimaryObjectHash, req.SizeBytes, req.MimeType, storageNodeID); regErr != nil {
				writeJSON(w, http.StatusBadRequest, map[string]string{"error": regErr.Error()})
				return
			}
		}
		registerThumbExternal := func(nodeKey, sizeKey, hashVal, folder string) error {
			nid, _ := raw[nodeKey].(string)
			nid = strings.TrimSpace(nid)
			hashVal = strings.TrimSpace(hashVal)
			if nid == "" || hashVal == "" {
				return nil
			}
			var sz int64
			if rawSz, ok := raw[sizeKey].(float64); ok && rawSz > 0 {
				sz = int64(rawSz)
			}
			_, regErr := svc.RegisterExternalObjectInNamespace(r.Context(), ownerNS, folder, hashVal, sz, "image/jpeg", nid)
			return regErr
		}
		if regErr := registerThumbExternal("thumb_sm_storage_node_id", "thumb_sm_size_bytes", req.ThumbSMHash, migrator.ObjectFolderThumbs); regErr != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": regErr.Error()})
			return
		}
		if regErr := registerThumbExternal("thumb_md_storage_node_id", "thumb_md_size_bytes", req.ThumbMDHash, migrator.ObjectFolderThumbs); regErr != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": regErr.Error()})
			return
		}
		enrichCommitRequestFromStorage(r.Context(), svc, &req)
		asset, err := appSvc.CommitAsset(req)
		if err != nil {
			status := http.StatusBadRequest
			if errors.Is(err, album.ErrQuotaExceeded) {
				status = http.StatusRequestEntityTooLarge
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusCreated, asset)
	})

	mux.HandleFunc("GET /app/v1/albums/sync", func(w http.ResponseWriter, r *http.Request) {
		uid, _ := strconv.ParseInt(r.URL.Query().Get("user_id"), 10, 64)
		uid = resolveActorID(r, uid)
		gid, _ := strconv.ParseInt(r.URL.Query().Get("group_id"), 10, 64)
		cursor, _ := strconv.ParseInt(r.URL.Query().Get("cursor"), 10, 64)
		excl := r.URL.Query().Get("exclude_screenshots") == "true"

		assets, err := appSvc.SyncChanges(uid, gid, cursor, excl)
		if err != nil {
			status := http.StatusBadRequest
			if errors.Is(err, album.ErrPermissionDenied) {
				status = http.StatusForbidden
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		probeBudget := 12
		for i := range assets {
			backfillAssetFromStorageIfNeeded(r.Context(), svc, appSvc, &assets[i], &probeBudget)
		}
		writeJSON(w, http.StatusOK, map[string]any{"assets": assets})
	})

	verifyPrivateToken := registerPrivateAlbumRoutes(mux, appSvc, resolveActorID)

	mux.HandleFunc("GET /app/v1/assets/{id}", func(w http.ResponseWriter, r *http.Request) {
		aid, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if opts.RequireAuth {
			if u, ok := authUserFromCtx(r.Context()); ok {
				if !appSvc.CanAccessAsset(u.ID, aid) {
					writeJSON(w, http.StatusForbidden, map[string]string{"error": "access denied"})
					return
				}
			}
		}
		asset, err := appSvc.GetAsset(aid)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		if asset.IsPrivate {
			uid := resolveActorID(r, 0)
			if uid != asset.OwnerID || !verifyPrivateToken(r.Header.Get("X-Private-Token"), uid) {
				writeJSON(w, http.StatusForbidden, map[string]string{"error": "private album locked"})
				return
			}
		}
		backfillAssetFromStorageIfNeeded(r.Context(), svc, appSvc, asset, nil)
		writeJSON(w, http.StatusOK, asset)
	})

	mux.HandleFunc("GET /app/v1/albums/similar-groups", func(w http.ResponseWriter, r *http.Request) {
		uid, _ := strconv.ParseInt(r.URL.Query().Get("user_id"), 10, 64)
		uid = resolveActorID(r, uid)
		writeJSON(w, http.StatusOK, map[string]any{"groups": appSvc.FindSimilarGroups(uid)})
	})

	mux.HandleFunc("GET /app/v1/albums/footprints", func(w http.ResponseWriter, r *http.Request) {
		uid, _ := strconv.ParseInt(r.URL.Query().Get("user_id"), 10, 64)
		uid = resolveActorID(r, uid)
		country := strings.TrimSpace(r.URL.Query().Get("country"))
		assets, err := appSvc.SyncChanges(uid, 0, 0, false)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, buildFootprintsResponse(assets, country))
	})

	mux.HandleFunc("GET /app/v1/albums/footprints/map", func(w http.ResponseWriter, r *http.Request) {
		data, err := uiFS.ReadFile("ui/china_cities.json")
		if err != nil {
			http.Error(w, "map not found", http.StatusNotFound)
			return
		}
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.Header().Set("Cache-Control", "public, max-age=86400")
		_, _ = w.Write(data)
	})

	// Upper-layer MyPhoto smart albums, architecture boundary & resumable chunked transfers
	registerMyPhotoAppExtensions(mux, appSvc, resolveActorID)
	registerChunkedTransferRoutes(
		mux,
		svc,
		resolveActorID,
		nil,
		func(r *http.Request) (*album.User, bool) { return authUserFromCtx(r.Context()) },
	)

	mux.HandleFunc("POST /app/v1/assets/batch-delete", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			ActorID  int64   `json:"actor_id"`
			AssetIDs []int64 `json:"asset_ids"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		actorID := resolveActorID(r, req.ActorID)
		for _, aid := range req.AssetIDs {
			if existing, err := appSvc.GetAsset(aid); err == nil && existing.IsPrivate && existing.OwnerID == actorID {
				if !verifyPrivateToken(r.Header.Get("X-Private-Token"), actorID) {
					writeJSON(w, http.StatusForbidden, map[string]string{"error": "private album locked"})
					return
				}
				break
			}
		}
		imm, del := appSvc.BatchDelete(actorID, req.AssetIDs, time.Now().UTC())
		writeJSON(w, http.StatusOK, map[string]any{
			"immediate_purge_ids": imm,
			"delayed_purge_ids":   del,
		})
	})

	mux.HandleFunc("POST /app/v1/assets/{id}/restore", func(w http.ResponseWriter, r *http.Request) {
		aid, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		var req struct {
			ActorID int64 `json:"actor_id"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		actorID := resolveActorID(r, req.ActorID)
		if existing, err := appSvc.GetAsset(aid); err == nil && existing.IsPrivate {
			if actorID != existing.OwnerID || !verifyPrivateToken(r.Header.Get("X-Private-Token"), actorID) {
				writeJSON(w, http.StatusForbidden, map[string]string{"error": "private album locked"})
				return
			}
		}
		asset, err := appSvc.RequestRestore(actorID, aid)
		if err != nil {
			status := http.StatusBadRequest
			if errors.Is(err, album.ErrPermissionDenied) {
				status = http.StatusForbidden
			} else if errors.Is(err, album.ErrNotFound) {
				status = http.StatusNotFound
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, asset)
	})

	handleAssetUpdate := func(w http.ResponseWriter, r *http.Request) {
		aid, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		var req struct {
			ActorID          int64  `json:"actor_id"`
			OriginalFilename string `json:"original_filename"`
			IsScreenshot     *bool  `json:"is_screenshot"`
			ThumbSMHash      string `json:"thumb_sm_hash"`
			ThumbMDHash      string `json:"thumb_md_hash"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		actorID := resolveActorID(r, req.ActorID)
		if existing, err := appSvc.GetAsset(aid); err == nil && existing.IsPrivate {
			if actorID != existing.OwnerID || !verifyPrivateToken(r.Header.Get("X-Private-Token"), actorID) {
				writeJSON(w, http.StatusForbidden, map[string]string{"error": "private album locked"})
				return
			}
		}
		asset, err := appSvc.UpdateAsset(actorID, aid, req.OriginalFilename, req.IsScreenshot)
		if err != nil {
			status := http.StatusBadRequest
			if errors.Is(err, album.ErrPermissionDenied) {
				status = http.StatusForbidden
			} else if errors.Is(err, album.ErrNotFound) {
				status = http.StatusNotFound
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		if sm, md := strings.TrimSpace(req.ThumbSMHash), strings.TrimSpace(req.ThumbMDHash); sm != "" || md != "" {
			if updated, changed := appSvc.BackfillAssetMetadata(aid, album.CommitRequest{
				ThumbSMHash: sm,
				ThumbMDHash: md,
			}); changed && updated != nil {
				asset = updated
			}
		}
		writeJSON(w, http.StatusOK, asset)
	}
	mux.HandleFunc("PATCH /app/v1/assets/{id}", handleAssetUpdate)
	mux.HandleFunc("PUT /app/v1/assets/{id}", handleAssetUpdate)

	jwtMgr := auth.NewJWTManager(os.Getenv("MESHIMAGE_JWT_SECRET"), 30*24*time.Hour)
	loadLogtoVerifier := func() *auth.OIDCVerifier {
		ep := cfgMgr.GetString("logto.endpoint")
		appID := cfgMgr.GetString("logto.app_id")
		if ep == "" {
			ep = os.Getenv("MESHIMAGE_LOGTO_ENDPOINT")
		}
		if appID == "" {
			appID = os.Getenv("MESHIMAGE_LOGTO_APP_ID")
		}
		return auth.NewOIDCVerifier(auth.LogtoConfig{
			Endpoint:  ep,
			AppID:     appID,
			AppSecret: cfgMgr.GetString("logto.app_secret"),
			Resource:  cfgMgr.GetString("logto.resource"),
		})
	}

	mux.HandleFunc("GET /app/v1/auth/oidc/config", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, loadLogtoVerifier().PublicConfig())
	})

	mux.HandleFunc("PUT /app/v1/auth/oidc/config", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		var req struct {
			Endpoint  string `json:"endpoint"`
			AppID     string `json:"app_id"`
			AppSecret string `json:"app_secret"`
			Resource  string `json:"resource"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		cfgMgr.SetConfig("logto.endpoint", strings.TrimRight(req.Endpoint, "/"), "string", "Logto OIDC endpoint")
		cfgMgr.SetConfig("logto.app_id", req.AppID, "string", "Logto App ID")
		if req.AppSecret != "" {
			cfgMgr.SetConfig("logto.app_secret", req.AppSecret, "string", "Logto App Secret")
		}
		cfgMgr.SetConfig("logto.resource", req.Resource, "string", "Logto API Resource")
		writeJSON(w, http.StatusOK, loadLogtoVerifier().PublicConfig())
	})

	mux.HandleFunc("POST /app/v1/auth/oidc/callback", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Code         string `json:"code"`
			RedirectURI  string `json:"redirect_uri"`
			CodeVerifier string `json:"code_verifier"`
			IDToken      string `json:"id_token"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		v := loadLogtoVerifier()
		if !v.Enabled() {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "logto oidc is not configured"})
			return
		}
		idTok := req.IDToken
		if idTok == "" && req.Code != "" {
			var err error
			idTok, _, err = v.ExchangeCode(r.Context(), req.Code, req.RedirectURI, req.CodeVerifier)
			if err != nil {
				writeJSON(w, http.StatusUnauthorized, map[string]string{"error": err.Error()})
				return
			}
		}
		if idTok == "" {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "code or id_token is required"})
			return
		}
		claims, err := v.VerifyToken(r.Context(), idTok)
		if err != nil {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": err.Error()})
			return
		}
		user, err := appSvc.FindOrCreateByOIDC(claims.Sub, claims.Name, claims.Email, claims.Picture, album.DefaultUserQuotaBytes)
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		ip, region := analyzeLoginRegion(r, "")
		if updated, err := appSvc.RecordLoginLocation(user.ID, ip, region); err == nil {
			user = updated
		}
		sessionTok, err := jwtMgr.Issue(user.ID, user.Username, "logto-oidc")
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"token": sessionTok,
			"user":  user,
		})
	})

	mux.HandleFunc("GET /app/v1/auth/me", func(w http.ResponseWriter, r *http.Request) {
		authHdr := r.Header.Get("Authorization")
		if !strings.HasPrefix(authHdr, "Bearer ") {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "missing bearer token"})
			return
		}
		tok := strings.TrimSpace(strings.TrimPrefix(authHdr, "Bearer "))
		if claims, err := jwtMgr.Verify(tok); err == nil {
			if u, err := appSvc.GetUser(claims.UserID); err == nil {
				writeJSON(w, http.StatusOK, u)
				return
			}
			writeJSON(w, http.StatusOK, claims)
			return
		}
		v := loadLogtoVerifier()
		if v.Enabled() {
			if oidcClaims, err := v.VerifyToken(r.Context(), tok); err == nil {
				u, err := appSvc.FindOrCreateByOIDC(oidcClaims.Sub, oidcClaims.Name, oidcClaims.Email, oidcClaims.Picture, album.DefaultUserQuotaBytes)
				if err == nil {
					writeJSON(w, http.StatusOK, u)
					return
				}
			}
		}
		writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "invalid token"})
	})
	mux.HandleFunc("POST /app/v1/auth/refresh", func(w http.ResponseWriter, r *http.Request) {
		u, ok := authUserFromCtx(r.Context())
		if !ok || u == nil {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "authentication required"})
			return
		}
		tok, err := jwtMgr.Issue(u.ID, u.Username, "session-refresh")
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"token": tok,
			"user":  u,
		})
	})
	mux.HandleFunc("POST /app/v1/auth/login", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			UserID   int64  `json:"user_id"`
			Username string `json:"username"`
			Password string `json:"password"`
			DeviceID string `json:"device_id"`
			Region   string `json:"region"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.Username == "" {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "username is required"})
			return
		}
		uid := req.UserID
		var authedUser *album.User
		if opts.RequireAuth || req.Password != "" {
			u, err := appSvc.VerifyPassword(req.Username, req.Password)
			if err != nil {
				writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "invalid username or password"})
				return
			}
			uid = u.ID
			authedUser = u
		} else if uid > 0 {
			authedUser, _ = appSvc.GetUser(uid)
		}
		ip, region := analyzeLoginRegion(r, req.Region)
		if uid > 0 {
			if updated, err := appSvc.RecordLoginLocation(uid, ip, region); err == nil {
				authedUser = updated
			}
		}
		tok, err := jwtMgr.Issue(uid, req.Username, req.DeviceID)
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"token":        tok,
			"user_id":      uid,
			"login_ip":     ip,
			"login_region": region,
			"user":         authedUser,
		})
	})

	mux.HandleFunc("POST /app/v1/backup/upload-init", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Region      string `json:"region"`
			Replicas    int    `json:"replicas"`
			ObjectHash  string `json:"object_hash"`
			ContentType string `json:"content_type"`
			SizeBytes   int64  `json:"size_bytes"`
			Variant     string `json:"variant"`
		}
		_ = json.NewDecoder(r.Body).Decode(&req)
		if req.Replicas <= 0 {
			req.Replicas = 2
		}
		ct := strings.TrimSpace(req.ContentType)
		if ct == "" {
			ct = "application/octet-stream"
		}
		folder := objectFolderForVariant(req.Variant)

		var uPinned, uRegion, ownerNS string
		if u, ok := authUserFromCtx(r.Context()); ok {
			uPinned = u.PinnedStorageID
			uRegion = u.LastLoginRegion
			ownerNS = album.UserNamespace(u.ID)
		}

		directNodeID := ""
		if uPinned != "" {
			if isDirectTransferNode(uPinned) {
				directNodeID = uPinned
			}
		} else if req.ObjectHash != "" {
			prefRegion := req.Region
			if prefRegion == "" && uRegion != "" && uRegion != "local-lan" && uRegion != "public-unknown" {
				prefRegion = uRegion
			}
			if targets, err := scheduler.SelectTargets(nodes.List(), scheduler.Config{DefaultMaxUsagePct: 85}, scheduler.PlacementRequest{
				ObjectSizeBytes: req.SizeBytes,
				PreferredRegion: prefRegion,
				TargetReplicas:  req.Replicas,
			}); err == nil && len(targets) > 0 && isDirectTransferNode(targets[0].ID) {
				directNodeID = targets[0].ID
			}
		}

		if directNodeID != "" && req.ObjectHash != "" {
			storageKey := migrator.ObjectStorageKey(ownerNS, folder, req.ObjectHash)
			if presignedURL, err := svc.PresignPutForNode(r.Context(), directNodeID, storageKey, ct, 15*time.Minute); err == nil && presignedURL != "" {
				writeJSON(w, http.StatusOK, map[string]any{
					"upload_method":     "PUT",
					"direct_upload":     true,
					"upload_url":        presignedURL,
					"upload_headers":    map[string]string{"Content-Type": ct},
					"target_node_id":    directNodeID,
					"pinned_storage_id": uPinned,
					"replicas":          1,
				})
				return
			}
		}

		variantQuery := ""
		if v := strings.TrimSpace(req.Variant); v != "" {
			variantQuery = "&variant=" + v
		}
		if uPinned != "" {
			writeJSON(w, http.StatusOK, map[string]any{
				"upload_method":     "PUT",
				"direct_upload":     false,
				"pinned_storage_id": uPinned,
				"replicas":          1,
				"upload_path":       "/api/v1/objects?pinned_storage_id=" + uPinned + variantQuery,
			})
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"upload_method": "PUT",
			"direct_upload": false,
			"upload_path":   "/api/v1/objects?region=" + req.Region + "&replicas=" + strconv.Itoa(req.Replicas) + variantQuery,
		})
	})

	mux.HandleFunc("GET /media/v1/assets/{id}/{variant}", func(w http.ResponseWriter, r *http.Request) {
		aid, _ := strconv.ParseInt(r.PathValue("id"), 10, 64)
		variant := r.PathValue("variant")
		if opts.RequireAuth {
			if u, ok := authUserFromCtx(r.Context()); ok {
				if !appSvc.CanAccessAsset(u.ID, aid) {
					writeJSON(w, http.StatusForbidden, map[string]string{"error": "access denied"})
					return
				}
			}
		}
		asset, err := appSvc.GetAsset(aid)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		if asset.IsPrivate {
			uid := resolveActorID(r, 0)
			if uid != asset.OwnerID || !verifyPrivateToken(r.Header.Get("X-Private-Token"), uid) {
				writeJSON(w, http.StatusForbidden, map[string]string{"error": "private album locked"})
				return
			}
		}

		ownerNS := album.UserNamespace(asset.OwnerID)
		requestFolder := objectFolderForVariant(variant)
		primaryHash := strings.TrimSpace(asset.PrimaryObjectHash)
		thumbSMHash := strings.TrimSpace(asset.ThumbSMHash)
		thumbMDHash := strings.TrimSpace(asset.ThumbMDHash)
		pairedHash := strings.TrimSpace(asset.PairedVideoHash)

		targetHash := primaryHash
		hasThumbBlob := false
		switch variant {
		case "thumb_sm":
			if thumbSMHash != "" {
				if _, ok := svc.GetObjectMetaInNamespace(ownerNS, thumbSMHash); ok {
					targetHash = thumbSMHash
					hasThumbBlob = true
				}
			}
		case "thumb_md":
			if thumbMDHash != "" {
				if _, ok := svc.GetObjectMetaInNamespace(ownerNS, thumbMDHash); ok {
					targetHash = thumbMDHash
					hasThumbBlob = true
				}
			}
		case "motion":
			if pairedHash == "" {
				writeJSON(w, http.StatusNotFound, map[string]string{"error": "no paired live photo video"})
				return
			}
			targetHash = pairedHash
		}

		if (variant == "original" || variant == "motion") && asset.StorageTier == "ARCHIVE" && asset.RestoreStatus != "RESTORED" {
			writeJSON(w, http.StatusConflict, map[string]any{
				"error":            "archive_restore_required",
				"restore_required": true,
				"storage_tier":     asset.StorageTier,
				"restore_status":   asset.RestoreStatus,
				"thumb_md_path":    asset.ThumbMDPath,
			})
			return
		}

		// 未上传有效缩略图对象（或缩略图对象在存储节点中缺失）时，针对图片按需实时生成低分辨率缩略图
		if (variant == "thumb_sm" || variant == "thumb_md") && !hasThumbBlob {
			if serveGeneratedThumbnail(w, r, svc, asset, variant) {
				return
			}
			// 若请求 thumb_md 但未能生成（如视频、HEIC 或 >24MB 原图），优先降级使用已存在的 thumb_sm，避免回退为整张原图/原视频
			if variant == "thumb_md" && thumbSMHash != "" {
				if _, ok := svc.GetObjectMetaInNamespace(ownerNS, thumbSMHash); ok {
					targetHash = thumbSMHash
					hasThumbBlob = true
				}
			}
			if !hasThumbBlob && strings.EqualFold(string(asset.MediaType), "video") {
				writeJSON(w, http.StatusNotFound, map[string]string{"error": "video thumbnail not available"})
				return
			}
		}

		if directMap := directTransferNodesMap(); len(directMap) > 0 {
			if _, directURL, err := svc.PresignGetForObjectInNamespace(r.Context(), ownerNS, requestFolder, targetHash, directMap, 10*time.Minute); err == nil && directURL != "" {
				http.Redirect(w, r, directURL, http.StatusFound)
				return
			}
		}

		serveObjectWithRange(w, r, svc, ownerNS, requestFolder, targetHash, r.URL.Query().Get("region"))
	})

	// External cloud storage management (Aliyun OSS, AWS S3, MinIO, Cloudflare R2)
	cloudNodeID := CloudNodeID
	buildCloudDriver := BuildCloudDriver
	openDriverByStorageID := func(id int64) (*config.Credential, driver.StorageDriver, error) {
		cred, err := cfgMgr.GetCredentialRaw(id)
		if err != nil {
			return nil, nil, err
		}
		secret, err := cfgMgr.GetDecryptedSecret(id)
		if err != nil {
			return nil, nil, err
		}
		drv, err := buildCloudDriver(cred.Provider, cred.Endpoint, cred.Region, cred.Bucket, cred.AccessKeyID, secret, "")
		return cred, drv, err
	}

	mux.HandleFunc("GET /api/v1/external-storages", func(w http.ResponseWriter, _ *http.Request) {
		creds := cfgMgr.ListCredentials()
		type storageView struct {
			config.Credential
			NodeID         string  `json:"node_id"`
			NodeStatus     string  `json:"node_status"`
			DirectTransfer bool    `json:"direct_transfer"`
			TotalBytes     int64   `json:"total_bytes"`
			UsedBytes      int64   `json:"used_bytes"`
			FreeBytes      int64   `json:"free_bytes"`
			UsagePct       float64 `json:"usage_pct"`
		}
		out := make([]storageView, 0, len(creds))
		for _, c := range creds {
			nid := cloudNodeID(c.Provider, c.Bucket)
			status := "UNREGISTERED"
			var totalB, usedB, freeB int64
			var pct float64
			if n, err := nodes.Get(nid); err == nil {
				status = string(n.Status)
				totalB = n.TotalBytes
				usedB = n.UsedBytes
				freeB = n.FreeBytes
				if totalB > 0 {
					pct = float64(usedB) * 100 / float64(totalB)
				}
			}
			out = append(out, storageView{
				Credential:     c,
				NodeID:         nid,
				NodeStatus:     status,
				DirectTransfer: isDirectTransferNode(nid),
				TotalBytes:     totalB,
				UsedBytes:      usedB,
				FreeBytes:      freeB,
				UsagePct:       pct,
			})
		}
		writeJSON(w, http.StatusOK, map[string]any{"storages": out})
	})

	mux.HandleFunc("PUT /api/v1/external-storages/{id}/transfer-mode", func(w http.ResponseWriter, r *http.Request) {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid storage id"})
			return
		}
		cred, err := cfgMgr.GetCredentialRaw(id)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		var req struct {
			DirectTransfer bool `json:"direct_transfer"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		nid := cloudNodeID(cred.Provider, cred.Bucket)
		setDirectTransferNode(nid, req.DirectTransfer)
		writeJSON(w, http.StatusOK, map[string]any{
			"node_id":         nid,
			"direct_transfer": req.DirectTransfer,
		})
	})

	mux.HandleFunc("PUT /api/v1/external-storages/{id}/quota", func(w http.ResponseWriter, r *http.Request) {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid storage id"})
			return
		}
		cred, err := cfgMgr.GetCredentialRaw(id)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		var req struct {
			TotalGB    float64 `json:"total_gb"`
			TotalBytes int64   `json:"total_bytes"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		totalBytes := req.TotalBytes
		if totalBytes <= 0 && req.TotalGB > 0 {
			totalBytes = int64(req.TotalGB * 1024 * 1024 * 1024)
		}
		if totalBytes <= 0 {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "total_gb or total_bytes must be > 0"})
			return
		}
		nid := cloudNodeID(cred.Provider, cred.Bucket)
		n, err := nodes.Get(nid)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": "cloud node not registered"})
			return
		}
		n.TotalBytes = totalBytes
		if n.UsedBytes >= totalBytes {
			n.FreeBytes = 0
		} else {
			n.FreeBytes = totalBytes - n.UsedBytes
		}
		nodes.Register(n)
		cfgMgr.SetConfig("external_storage.quota_bytes."+nid, strconv.FormatInt(totalBytes, 10), "int64", "External storage quota bytes")
		writeJSON(w, http.StatusOK, map[string]any{
			"node_id":     nid,
			"total_bytes": n.TotalBytes,
			"used_bytes":  n.UsedBytes,
			"free_bytes":  n.FreeBytes,
		})
	})

	mux.HandleFunc("POST /api/v1/external-storages", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			Name            string `json:"name"`
			Provider        string `json:"provider"`
			Endpoint        string `json:"endpoint"`
			Region          string `json:"region"`
			Bucket          string `json:"bucket"`
			AccessKeyID     string `json:"access_key_id"`
			SecretAccessKey string `json:"secret_access_key"`
			Prefix          string `json:"prefix"`
			TotalGB         int64  `json:"total_gb"`
			DirectTransfer  bool   `json:"direct_transfer"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		req.Provider = strings.ToUpper(strings.TrimSpace(req.Provider))
		if req.Name == "" {
			req.Name = strings.ToLower(req.Provider) + "-" + req.Bucket
		}
		if req.Region == "" {
			req.Region = "cn-guangzhou"
		}
		if req.TotalGB <= 0 {
			req.TotalGB = 1024
		}

		drv, err := buildCloudDriver(req.Provider, req.Endpoint, req.Region, req.Bucket, req.AccessKeyID, req.SecretAccessKey, req.Prefix)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		health, probeErr := drv.ProbeHealth(r.Context())
		if probeErr != nil || !health.Healthy {
			msg := "unhealthy"
			if probeErr != nil {
				msg = probeErr.Error()
			}
			writeJSON(w, http.StatusBadGateway, map[string]any{
				"error":   "connectivity probe failed: " + msg,
				"healthy": false,
			})
			return
		}

		cred, err := cfgMgr.SaveCredential(req.Name, req.Provider, req.Endpoint, req.Region, req.Bucket, req.AccessKeyID, req.SecretAccessKey)
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		nid := cloudNodeID(req.Provider, req.Bucket)
		totalBytes := req.TotalGB * 1024 * 1024 * 1024
		nodes.Register(node.Node{
			ID:         nid,
			Name:       req.Name,
			RoleMode:   node.RoleStorageOnly,
			DriverType: req.Provider,
			Region:     req.Region,
			Endpoint:   req.Endpoint,
			DiskType:   node.DiskCloudObject,
			TotalBytes: totalBytes,
			FreeBytes:  totalBytes,
			MaxBWMbps:  1000,
		})
		svc.RegisterDriver(nid, drv)
		setDirectTransferNode(nid, req.DirectTransfer)
		cfgMgr.SetConfig("external_storage.quota_bytes."+nid, strconv.FormatInt(totalBytes, 10), "int64", "External storage quota bytes")

		writeJSON(w, http.StatusCreated, map[string]any{
			"id":              cred.ID,
			"name":            cred.Name,
			"provider":        cred.Provider,
			"node_id":         nid,
			"node_status":     node.StatusActive,
			"direct_transfer": req.DirectTransfer,
			"health":          health,
		})
	})

	mux.HandleFunc("POST /api/v1/external-storages/{id}/probe", func(w http.ResponseWriter, r *http.Request) {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid storage id"})
			return
		}
		cred, err := cfgMgr.GetCredentialRaw(id)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		secret, err := cfgMgr.GetDecryptedSecret(id)
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		drv, err := buildCloudDriver(cred.Provider, cred.Endpoint, cred.Region, cred.Bucket, cred.AccessKeyID, secret, "")
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		health, probeErr := drv.ProbeHealth(r.Context())
		nid := cloudNodeID(cred.Provider, cred.Bucket)
		if probeErr == nil && health.Healthy {
			if n, err := nodes.Get(nid); err == nil {
				_, _ = nodes.Heartbeat(nid, node.HeartbeatPayload{
					UsedBytes:     n.UsedBytes,
					FreeBytes:     n.FreeBytes,
					CurrentBWMbps: n.MaxBWMbps,
				})
			}
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"node_id": nid,
			"health":  health,
			"error":   errString(probeErr),
		})
	})

	mux.HandleFunc("DELETE /api/v1/external-storages/{id}", func(w http.ResponseWriter, r *http.Request) {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid storage id"})
			return
		}
		if err := cfgMgr.DeleteCredential(id); err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
	})

	// External storage file browser (list / upload <=10MB / download / delete)
	mux.HandleFunc("GET /api/v1/external-storages/{id}/objects", func(w http.ResponseWriter, r *http.Request) {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid storage id"})
			return
		}
		cred, drv, err := openDriverByStorageID(id)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		prefix := r.URL.Query().Get("prefix")
		if ossDrv, ok := drv.(*aliyunoss.Driver); ok {
			objs, err := ossDrv.ListObjects(prefix, 200)
			if err != nil {
				writeJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
				return
			}
			writeJSON(w, http.StatusOK, map[string]any{"objects": objs})
			return
		}
		// Fallback for S3-compatible drivers: list objects placed on this node via control-plane metadata.
		nid := cloudNodeID(cred.Provider, cred.Bucket)
		all := svc.ListObjects()
		var objs []aliyunoss.BucketObject
		for _, o := range all {
			if o.NodeIDs[nid] && (prefix == "" || strings.HasPrefix(o.Hash, prefix)) {
				objs = append(objs, aliyunoss.BucketObject{
					Key:          o.Hash,
					SizeBytes:    o.SizeBytes,
					StorageClass: "STANDARD",
				})
			}
		}
		writeJSON(w, http.StatusOK, map[string]any{"objects": objs})
	})

	mux.HandleFunc("POST /api/v1/external-storages/{id}/objects", func(w http.ResponseWriter, r *http.Request) {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid storage id"})
			return
		}
		cred, drv, err := openDriverByStorageID(id)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		key := strings.TrimLeft(r.URL.Query().Get("key"), "/")
		if key == "" {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "query parameter 'key' is required"})
			return
		}
		const maxUpload = 10 * 1024 * 1024 // 10MB safety cap
		r.Body = http.MaxBytesReader(w, r.Body, maxUpload+1)
		data, err := readAllLimited(r.Body, maxUpload)
		if err != nil {
			writeJSON(w, http.StatusRequestEntityTooLarge, map[string]string{"error": "file exceeds 10MB safety limit"})
			return
		}
		nid := cloudNodeID(cred.Provider, cred.Bucket)
		if n, err := nodes.Get(nid); err == nil && n.TotalBytes > 0 {
			if n.UsedBytes+int64(len(data)) > n.TotalBytes {
				writeJSON(w, http.StatusInsufficientStorage, map[string]any{
					"error":       "external storage quota exceeded",
					"total_bytes": n.TotalBytes,
					"used_bytes":  n.UsedBytes,
				})
				return
			}
		}
		ct := r.Header.Get("Content-Type")
		if ct == "" {
			ct = "application/octet-stream"
		}
		if err := drv.Put(r.Context(), key, strings.NewReader(string(data)), int64(len(data)), driver.ObjectMeta{
			Key:         key,
			SizeBytes:   int64(len(data)),
			ContentType: ct,
		}); err != nil {
			writeJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
			return
		}
		if n, err := nodes.Get(nid); err == nil {
			newUsed := n.UsedBytes + int64(len(data))
			var newFree int64
			if n.TotalBytes > newUsed {
				newFree = n.TotalBytes - newUsed
			}
			_, _ = nodes.Heartbeat(nid, node.HeartbeatPayload{
				UsedBytes:     newUsed,
				FreeBytes:     newFree,
				CurrentBWMbps: n.MaxBWMbps,
			})
		}
		writeJSON(w, http.StatusCreated, map[string]any{"key": key, "size_bytes": len(data)})
	})

	mux.HandleFunc("GET /api/v1/external-storages/{id}/objects/download", func(w http.ResponseWriter, r *http.Request) {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid storage id"})
			return
		}
		_, drv, err := openDriverByStorageID(id)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		key := strings.TrimLeft(r.URL.Query().Get("key"), "/")
		if key == "" {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "key is required"})
			return
		}
		rc, meta, err := drv.Get(r.Context(), key, nil)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		defer rc.Close()
		if meta.ContentType != "" {
			w.Header().Set("Content-Type", meta.ContentType)
		}
		_, _ = writeStream(w, rc)
	})

	mux.HandleFunc("DELETE /api/v1/external-storages/{id}/objects", func(w http.ResponseWriter, r *http.Request) {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid storage id"})
			return
		}
		_, drv, err := openDriverByStorageID(id)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		key := strings.TrimLeft(r.URL.Query().Get("key"), "/")
		if key == "" {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "key is required"})
			return
		}
		if err := drv.Delete(r.Context(), key); err != nil {
			writeJSON(w, http.StatusBadGateway, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"status": "deleted", "key": key})
	})

	// External storage ACL & Data Security policy (Hotlink Referer + CORS + TLS version)
	mux.HandleFunc("GET /api/v1/external-storages/{id}/policy", func(w http.ResponseWriter, r *http.Request) {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid storage id"})
			return
		}
		if _, err := cfgMgr.GetCredential(id); err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, cfgMgr.GetStoragePolicy(id))
	})

	mux.HandleFunc("PUT /api/v1/external-storages/{id}/policy", func(w http.ResponseWriter, r *http.Request) {
		id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid storage id"})
			return
		}
		_, drv, err := openDriverByStorageID(id)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		var pol config.StoragePolicy
		if err := json.NewDecoder(r.Body).Decode(&pol); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if err := cfgMgr.SaveStoragePolicy(id, pol); err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		var syncWarnings []string
		if ossDrv, ok := drv.(*aliyunoss.Driver); ok {
			if err := ossDrv.ApplyACL(pol.ACL); err != nil {
				syncWarnings = append(syncWarnings, "acl: "+err.Error())
			}
			if err := ossDrv.ApplyReferer(pol.AllowEmptyReferer, pol.RefererWhitelist); err != nil {
				syncWarnings = append(syncWarnings, "referer: "+err.Error())
			}
			origins := splitCSV(pol.CORSAllowedOrigin)
			methods := splitCSV(pol.CORSAllowedMethod)
			headers := splitCSV(pol.CORSAllowedHeader)
			if err := ossDrv.ApplyCORS(origins, methods, headers, pol.CORSMaxAgeSeconds); err != nil {
				syncWarnings = append(syncWarnings, "cors: "+err.Error())
			}
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"policy":        cfgMgr.GetStoragePolicy(id),
			"sync_warnings": syncWarnings,
		})
	})

	// Client artifact downloads (Android APK, Desktop sync CLI)
	resolveArtifact := func(filename string) string {
		candidates := []string{
			filepath.Join("..", "bin", "downloads", filename),
			filepath.Join("..", "bin", filename),
			filepath.Join("bin", "downloads", filename),
			filepath.Join("bin", filename),
		}
		if dir := os.Getenv("MESHIMAGE_DOWNLOAD_DIR"); dir != "" {
			candidates = append([]string{filepath.Join(dir, filename)}, candidates...)
		}
		for _, p := range candidates {
			if st, err := os.Stat(p); err == nil && !st.IsDir() {
				return p
			}
		}
		return ""
	}

	type releaseMeta struct {
		Version   string `json:"version"`
		BuildTime string `json:"build_time"`
	}
	type cachedReleaseMeta struct {
		meta      releaseMeta
		fetchedAt time.Time
	}
	var releaseMetaMu sync.Mutex
	releaseMetaCache := make(map[string]cachedReleaseMeta)
	fetchLatestReleaseMeta := func(filename string) (releaseMeta, bool) {
		releaseMetaMu.Lock()
		if cached, ok := releaseMetaCache[filename]; ok && time.Since(cached.fetchedAt) < 5*time.Minute {
			releaseMetaMu.Unlock()
			return cached.meta, true
		}
		releaseMetaMu.Unlock()

		base := strings.TrimRight(os.Getenv("MESHIMAGE_RELEASE_META_BASE"), "/")
		if base == "" {
			base = "https://github.com/liyuliang/meshimage/releases/latest/download"
		}
		client := &http.Client{Timeout: 4 * time.Second}
		resp, err := client.Get(base + "/" + filename + ".meta.json")
		if err == nil {
			defer resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				raw, _ := io.ReadAll(io.LimitReader(resp.Body, 64*1024))
				raw = bytes.TrimPrefix(raw, []byte("\xef\xbb\xbf"))
				var meta releaseMeta
				if json.Unmarshal(raw, &meta) == nil && meta.Version != "" {
					releaseMetaMu.Lock()
					releaseMetaCache[filename] = cachedReleaseMeta{meta: meta, fetchedAt: time.Now()}
					releaseMetaMu.Unlock()
					return meta, true
				}
			}
		}
		if p := resolveArtifact(filename); p != "" {
			if raw, err := os.ReadFile(p + ".meta.json"); err == nil {
				raw = bytes.TrimPrefix(raw, []byte("\xef\xbb\xbf"))
				var meta releaseMeta
				if json.Unmarshal(raw, &meta) == nil && meta.Version != "" {
					return meta, true
				}
			}
		}
		return releaseMeta{}, false
	}

	mux.HandleFunc("GET /api/v1/downloads", func(w http.ResponseWriter, _ *http.Request) {
		type artifactItem struct {
			ID          string `json:"id"`
			Name        string `json:"name"`
			Platform    string `json:"platform"`
			Filename    string `json:"filename"`
			Version     string `json:"version"`
			BuildTime   string `json:"build_time"`
			Available   bool   `json:"available"`
			SizeBytes   int64  `json:"size_bytes"`
			UpdatedAt   string `json:"updated_at,omitempty"`
			DownloadURL string `json:"download_url"`
			ReleaseURL  string `json:"release_url,omitempty"`
			BuildHint   string `json:"build_hint"`
		}
		const githubAPKURL = "https://github.com/liyuliang/meshimage/releases/latest/download/meshimage-android.apk"
		const githubReleasePage = "https://github.com/liyuliang/meshimage/releases/latest"
		specs := []artifactItem{
			{
				ID:          "android-apk",
				Name:        "MeshImage Android 客户端 (Flutter)",
				Platform:    "Android (.apk)",
				Filename:    "meshimage-android.apk",
				Version:     "1.0.0",
				Available:   true,
				DownloadURL: githubAPKURL,
				ReleaseURL:  githubReleasePage,
				BuildHint:   "由 GitHub Actions CI 自动构建并发布至 Releases",
			},
			{
				ID:          "desktop-win",
				Name:        "MeshImage 桌面同步客户端",
				Platform:    "Windows (.exe)",
				Filename:    "meshimage-desktop.exe",
				Version:     "1.0.0",
				DownloadURL: "/downloads/meshimage-desktop.exe",
				ReleaseURL:  githubReleasePage,
				BuildHint:   "执行 make build-desktop 或从 GitHub Releases 下载",
			},
		}
		for i := range specs {
			if p := resolveArtifact(specs[i].Filename); p != "" {
				if st, err := os.Stat(p); err == nil {
					specs[i].Available = true
					specs[i].SizeBytes = st.Size()
					specs[i].UpdatedAt = st.ModTime().UTC().Format(time.RFC3339)
					specs[i].BuildTime = st.ModTime().Format("2006-01-02 15:04:05")
				}
			}
			if meta, ok := fetchLatestReleaseMeta(specs[i].Filename); ok {
				specs[i].Version = meta.Version
				if meta.BuildTime != "" {
					specs[i].BuildTime = meta.BuildTime
				}
			}
		}
		writeJSON(w, http.StatusOK, map[string]any{"artifacts": specs})
	})

	mux.HandleFunc("GET /downloads/{filename}", func(w http.ResponseWriter, r *http.Request) {
		name := filepath.Base(r.PathValue("filename"))
		if name == "" || name == "." || name == ".." {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid filename"})
			return
		}
		p := resolveArtifact(name)
		if p == "" {
			writeJSON(w, http.StatusNotFound, map[string]string{
				"error": "artifact not built yet: " + name,
			})
			return
		}
		if strings.HasSuffix(strings.ToLower(name), ".apk") {
			w.Header().Set("Content-Type", "application/vnd.android.package-archive")
		} else {
			w.Header().Set("Content-Type", "application/octet-stream")
		}
		w.Header().Set("Content-Disposition", `attachment; filename="`+name+`"`)
		http.ServeFile(w, r, p)
	})

	// App version check & hot-update manifest
	type hotUpdateManifest struct {
		ConfigVersion      int    `json:"config_version"`
		Announcement       string `json:"announcement"`
		GalleryPageSize    int    `json:"gallery_page_size"`
		UploadConcurrency  int    `json:"upload_concurrency"`
		AutoSyncWifiOnly   bool   `json:"auto_sync_wifi_only"`
		UpdatedAt          string `json:"updated_at"`
	}
	loadHotManifest := func() hotUpdateManifest {
		m := hotUpdateManifest{
			ConfigVersion:     1,
			Announcement:      "MeshImage 已接入多云存储与 Logto OIDC",
			GalleryPageSize:   60,
			UploadConcurrency: 3,
			AutoSyncWifiOnly:  true,
			UpdatedAt:         time.Now().UTC().Format(time.RFC3339),
		}
		if raw := cfgMgr.GetString("app.hot_manifest"); raw != "" {
			_ = json.Unmarshal([]byte(raw), &m)
		}
		return m
	}

	mux.HandleFunc("GET /api/v1/app/update", func(w http.ResponseWriter, r *http.Request) {
		platform := strings.ToLower(strings.TrimSpace(r.URL.Query().Get("platform")))
		if platform == "" {
			platform = "android"
		}
		curVer := strings.TrimSpace(r.URL.Query().Get("current_version"))
		filename := "meshimage-android.apk"
		dlURL := "https://github.com/liyuliang/meshimage/releases/latest/download/meshimage-android.apk"
		if platform == "desktop" || platform == "windows" {
			platform = "desktop"
			filename = "meshimage-desktop.exe"
			dlURL = "https://github.com/liyuliang/meshimage/releases/latest/download/meshimage-desktop.exe"
		}
		latestVer := "1.0.0"
		buildTime := ""
		if meta, ok := fetchLatestReleaseMeta(filename); ok {
			latestVer = meta.Version
			buildTime = meta.BuildTime
		}
		hasUpdate := curVer != "" && compareSemver(latestVer, curVer) > 0
		writeJSON(w, http.StatusOK, map[string]any{
			"platform":            platform,
			"latest_version":      latestVer,
			"build_time":          buildTime,
			"has_update":          hasUpdate,
			"download_url":        dlURL,
			"release_page_url":    "https://github.com/liyuliang/meshimage/releases/latest",
			"hot_update_manifest": loadHotManifest(),
		})
	})

	// Client diagnostic log upload endpoint
	mux.HandleFunc("POST /app/v1/diagnostic/report", func(w http.ResponseWriter, r *http.Request) {
		var report struct {
			Entries    []json.RawMessage `json:"entries"`
			Device     string            `json:"device"`
			UserID     int64             `json:"user_id"`
			UploadedAt string            `json:"uploaded_at"`
		}
		if err := json.NewDecoder(io.LimitReader(r.Body, 2*1024*1024)).Decode(&report); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}

		// Log to server stdout for immediate visibility in production
		logLine := fmt.Sprintf("[DIAG-REPORT] user=%d device=%q entries=%d uploaded_at=%s",
			report.UserID, report.Device, len(report.Entries), report.UploadedAt)
		fmt.Println(logLine)
		for i, raw := range report.Entries {
			fmt.Printf("  [%d] %s\n", i, string(raw))
		}

		// Persist to disk if configured
		diagDir := os.Getenv("MESHIMAGE_DIAG_DIR")
		if diagDir == "" {
			diagDir = "diagnostic-reports"
		}
		_ = os.MkdirAll(diagDir, 0o755)
		fname := fmt.Sprintf("%s/diag_%d_%s.json", diagDir,
			report.UserID, time.Now().UTC().Format("20060102_150405"))
		if b, err := json.MarshalIndent(report, "", "  "); err == nil {
			_ = os.WriteFile(fname, b, 0o644)
		}

		writeJSON(w, http.StatusOK, map[string]any{
			"accepted": len(report.Entries),
			"message":  "diagnostic report received",
		})
	})

	mux.HandleFunc("PUT /api/v1/app/hot-config", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		var m hotUpdateManifest
		if err := json.NewDecoder(r.Body).Decode(&m); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if m.ConfigVersion <= 0 {
			m.ConfigVersion = loadHotManifest().ConfigVersion + 1
		}
		m.UpdatedAt = time.Now().UTC().Format(time.RFC3339)
		b, _ := json.Marshal(m)
		cfgMgr.SetConfig("app.hot_manifest", string(b), "json", "Mobile hot-update configuration")
		writeJSON(w, http.StatusOK, m)
	})

	// Mobile client diagnostic log reporting & admin inspection
	type clientLogEntry struct {
		ID          int64    `json:"id"`
		ReceivedAt  string   `json:"received_at"`
		UserID      int64    `json:"user_id"`
		Username    string   `json:"username"`
		AppVersion  string   `json:"app_version"`
		Platform    string   `json:"platform"`
		DeviceModel string   `json:"device_model"`
		OSVersion   string   `json:"os_version"`
		Reason      string   `json:"reason"`
		Summary     string   `json:"summary"`
		Logs        []string `json:"logs"`
	}
	var clientLogMu sync.Mutex
	var clientLogSeq int64
	clientLogRing := make([]clientLogEntry, 0, 100)

	sanitizeLogText := func(s string) string {
		s = strings.TrimSpace(s)
		if len(s) > 2000 {
			s = s[:2000] + "...(truncated)"
		}
		return s
	}

	mux.HandleFunc("POST /app/v1/logs", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			AppVersion  string   `json:"app_version"`
			Platform    string   `json:"platform"`
			DeviceModel string   `json:"device_model"`
			OSVersion   string   `json:"os_version"`
			Reason      string   `json:"reason"`
			Summary     string   `json:"summary"`
			Logs        []string `json:"logs"`
		}
		dec := json.NewDecoder(io.LimitReader(r.Body, 256*1024))
		if err := dec.Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if len(req.Logs) > 600 {
			req.Logs = req.Logs[len(req.Logs)-600:]
		}
		cleanedLogs := make([]string, 0, len(req.Logs))
		for _, line := range req.Logs {
			line = sanitizeLogText(line)
			if line == "" {
				continue
			}
			low := strings.ToLower(line)
			if strings.Contains(low, "bearer ") || strings.Contains(low, "authorization:") {
				continue
			}
			cleanedLogs = append(cleanedLogs, line)
		}

		var uid int64
		uname := ""
		if u, ok := authUserFromCtx(r.Context()); ok {
			uid = u.ID
			uname = u.Username
		}
		if strings.TrimSpace(req.Reason) == "" {
			req.Reason = "manual"
		}

		clientLogMu.Lock()
		clientLogSeq++
		entry := clientLogEntry{
			ID:          clientLogSeq,
			ReceivedAt:  time.Now().UTC().Format(time.RFC3339),
			UserID:      uid,
			Username:    uname,
			AppVersion:  sanitizeLogText(req.AppVersion),
			Platform:    sanitizeLogText(req.Platform),
			DeviceModel: sanitizeLogText(req.DeviceModel),
			OSVersion:   sanitizeLogText(req.OSVersion),
			Reason:      sanitizeLogText(req.Reason),
			Summary:     sanitizeLogText(req.Summary),
			Logs:        cleanedLogs,
		}
		clientLogRing = append(clientLogRing, entry)
		if len(clientLogRing) > 100 {
			clientLogRing = clientLogRing[len(clientLogRing)-100:]
		}
		clientLogMu.Unlock()

		log.Printf("[CLIENT_LOG #%d] user=%d(%s) app=%s platform=%s device=%q os=%q reason=%s lines=%d summary=%q",
			entry.ID, entry.UserID, entry.Username, entry.AppVersion, entry.Platform, entry.DeviceModel, entry.OSVersion, entry.Reason, len(entry.Logs), entry.Summary)
		for _, line := range entry.Logs {
			log.Printf("[CLIENT_LOG #%d] %s", entry.ID, line)
		}

		writeJSON(w, http.StatusCreated, map[string]any{
			"ok":             true,
			"id":             entry.ID,
			"accepted_lines": len(entry.Logs),
		})
	})

	mux.HandleFunc("GET /api/v1/admin/app/logs", func(w http.ResponseWriter, r *http.Request) {
		if !requireAdmin(w, r) {
			return
		}
		limit, _ := strconv.Atoi(r.URL.Query().Get("limit"))
		if limit <= 0 || limit > 100 {
			limit = 20
		}
		reasonFilter := strings.TrimSpace(r.URL.Query().Get("reason"))

		clientLogMu.Lock()
		out := make([]clientLogEntry, 0, limit)
		for i := len(clientLogRing) - 1; i >= 0 && len(out) < limit; i-- {
			e := clientLogRing[i]
			if reasonFilter != "" && e.Reason != reasonFilter {
				continue
			}
			out = append(out, e)
		}
		clientLogMu.Unlock()

		writeJSON(w, http.StatusOK, map[string]any{
			"count": len(out),
			"logs":  out,
		})
	})

	// S3 & OSS compatible northbound adapters
	mux.Handle("/s3/", http.StripPrefix("/s3", s3adapter.NewHandler(svc, 2)))
	mux.Handle("/oss/", http.StripPrefix("/oss", ossadapter.NewHandler(svc, 2)))

	if !opts.RequireAuth {
		return mux
	}

	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		p := r.URL.Path
		if isMyPhoto {
			isAdminOnlyPath := p == "/objects" ||
				strings.HasPrefix(p, "/api/v1/nodes") ||
				strings.HasPrefix(p, "/api/v1/cluster") ||
				strings.HasPrefix(p, "/api/v1/external-storages") ||
				strings.HasPrefix(p, "/api/v1/admin/") ||
				(p == "/api/v1/objects" && r.Method == http.MethodGet) ||
				(p == "/app/v1/auth/oidc/config" && r.Method == http.MethodPut) ||
				(p == "/api/v1/app/hot-config" && r.Method == http.MethodPut) ||
				strings.HasPrefix(p, "/s3/") ||
				strings.HasPrefix(p, "/oss/")
			if isAdminOnlyPath {
				writeJSON(w, http.StatusNotFound, map[string]string{"error": "not available on myphoto user port"})
				return
			}
		}
		isPublic := p == "/" ||
			(!isMyPhoto && p == "/objects") ||
			p == "/healthz" ||
			p == "/api/v1/app/update" ||
			strings.HasPrefix(p, "/downloads/") ||
			p == "/app/v1/auth/login" ||
			p == "/app/v1/auth/oidc/config" ||
			p == "/app/v1/auth/oidc/callback" ||
			(!isMyPhoto && (p == "/api/v1/nodes/join" ||
				p == "/api/v1/nodes/register" ||
				(strings.HasPrefix(p, "/api/v1/nodes/") && strings.HasSuffix(p, "/heartbeat"))))

		if isPublic {
			mux.ServeHTTP(w, r)
			return
		}

		authHdr := r.Header.Get("Authorization")
		tok := ""
		if strings.HasPrefix(authHdr, "Bearer ") {
			tok = strings.TrimSpace(strings.TrimPrefix(authHdr, "Bearer "))
		} else if qTok := r.URL.Query().Get("token"); qTok != "" {
			tok = qTok
		}
		if tok == "" {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "authentication required"})
			return
		}

		var authedUser *album.User
		if claims, err := jwtMgr.Verify(tok); err == nil {
			if u, err := appSvc.GetUser(claims.UserID); err == nil {
				authedUser = u
			} else {
				authedUser = &album.User{ID: claims.UserID, Username: claims.Username, Role: "user"}
			}
		} else {
			v := loadLogtoVerifier()
			if v.Enabled() {
				if oidcClaims, err := v.VerifyToken(r.Context(), tok); err == nil {
					if u, err := appSvc.FindOrCreateByOIDC(oidcClaims.Sub, oidcClaims.Name, oidcClaims.Email, oidcClaims.Picture, album.DefaultUserQuotaBytes); err == nil {
						authedUser = u
					}
				}
			}
		}
		if authedUser == nil {
			writeJSON(w, http.StatusUnauthorized, map[string]string{"error": "invalid or expired token"})
			return
		}
		if strings.HasPrefix(p, "/api/v1/external-storages") || strings.HasPrefix(p, "/api/v1/admin/") {
			if authedUser.Role != "admin" {
				writeJSON(w, http.StatusForbidden, map[string]string{"error": "admin permission required"})
				return
			}
		}
		mux.ServeHTTP(w, r.WithContext(withAuthUser(r.Context(), authedUser)))
	})
}

func compareSemver(a, b string) int {
	parse := func(v string) [3]int {
		v = strings.TrimPrefix(strings.TrimSpace(v), "v")
		if idx := strings.IndexByte(v, '+'); idx >= 0 {
			v = v[:idx]
		}
		if idx := strings.IndexByte(v, '-'); idx >= 0 {
			v = v[:idx]
		}
		parts := strings.Split(v, ".")
		var out [3]int
		for i := 0; i < 3 && i < len(parts); i++ {
			out[i], _ = strconv.Atoi(parts[i])
		}
		return out
	}
	pa, pb := parse(a), parse(b)
	for i := 0; i < 3; i++ {
		if pa[i] > pb[i] {
			return 1
		}
		if pa[i] < pb[i] {
			return -1
		}
	}
	return 0
}

var (
	ipRegionCacheMu sync.Mutex
	ipRegionCache   = make(map[string]string)
)

func extractClientIP(r *http.Request) string {
	if xff := strings.TrimSpace(r.Header.Get("X-Forwarded-For")); xff != "" {
		first := strings.TrimSpace(strings.Split(xff, ",")[0])
		if first != "" {
			return first
		}
	}
	if xri := strings.TrimSpace(r.Header.Get("X-Real-IP")); xri != "" {
		return xri
	}
	host, _, err := net.SplitHostPort(strings.TrimSpace(r.RemoteAddr))
	if err == nil && host != "" {
		return host
	}
	return strings.TrimSpace(r.RemoteAddr)
}

func analyzeLoginRegion(r *http.Request, explicitRegion string) (string, string) {
	ip := extractClientIP(r)
	if reg := strings.TrimSpace(explicitRegion); reg != "" {
		return ip, reg
	}
	if reg := strings.TrimSpace(r.Header.Get("X-Client-Region")); reg != "" {
		return ip, reg
	}
	if cf := strings.TrimSpace(r.Header.Get("CF-IPCountry")); cf != "" && cf != "XX" {
		return ip, strings.ToLower(cf)
	}
	parsed := net.ParseIP(ip)
	if parsed == nil || parsed.IsLoopback() || parsed.IsPrivate() || parsed.IsLinkLocalUnicast() {
		if def := strings.TrimSpace(os.Getenv("MESHIMAGE_DEFAULT_REGION")); def != "" {
			return ip, def
		}
		return ip, "local-lan"
	}

	ipRegionCacheMu.Lock()
	if cached, ok := ipRegionCache[ip]; ok {
		ipRegionCacheMu.Unlock()
		return ip, cached
	}
	ipRegionCacheMu.Unlock()

	region := "public-unknown"
	geoBase := strings.TrimRight(os.Getenv("MESHIMAGE_IP_GEO_BASE"), "/")
	if geoBase == "" {
		geoBase = "http://ip-api.com/json"
	}
	client := &http.Client{Timeout: 1500 * time.Millisecond}
	resp, err := client.Get(geoBase + "/" + ip + "?fields=status,countryCode,regionName,city")
	if err == nil {
		defer resp.Body.Close()
		if resp.StatusCode == http.StatusOK {
			var geo struct {
				Status      string `json:"status"`
				CountryCode string `json:"countryCode"`
				RegionName  string `json:"regionName"`
				City        string `json:"city"`
			}
			if json.NewDecoder(resp.Body).Decode(&geo) == nil && geo.Status == "success" && geo.CountryCode != "" {
				cc := strings.ToLower(geo.CountryCode)
				sub := strings.ToLower(strings.ReplaceAll(geo.RegionName, " ", "-"))
				if sub != "" {
					region = cc + "-" + sub
				} else {
					region = cc
				}
			}
		}
	}
	ipRegionCacheMu.Lock()
	ipRegionCache[ip] = region
	ipRegionCacheMu.Unlock()
	return ip, region
}

func writeStream(w http.ResponseWriter, rc interface{ Read([]byte) (int, error) }) (int64, error) {
	buf := make([]byte, 32*1024)
	var total int64
	for {
		n, err := rc.Read(buf)
		if n > 0 {
			written, wErr := w.Write(buf[:n])
			total += int64(written)
			if wErr != nil {
				return total, wErr
			}
		}
		if err != nil {
			return total, nil
		}
	}
}

func notImplemented(feature string) http.HandlerFunc {
	return func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusNotImplemented, map[string]string{
			"error":   "not_implemented",
			"feature": feature,
		})
	}
}

func writeJSON(w http.ResponseWriter, status int, payload any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(payload)
}

func errString(err error) string {
	if err == nil {
		return ""
	}
	return err.Error()
}

func readAllLimited(r io.Reader, max int64) ([]byte, error) {
	data, err := io.ReadAll(r)
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > max {
		return nil, errors.New("payload exceeds limit")
	}
	return data, nil
}

func splitCSV(s string) []string {
	var out []string
	for _, part := range strings.Split(s, ",") {
		if t := strings.TrimSpace(part); t != "" {
			out = append(out, t)
		}
	}
	return out
}

// CloudNodeID returns the canonical cluster node ID for an external cloud storage bucket.
func CloudNodeID(provider, bucket string) string {
	switch strings.ToUpper(provider) {
	case "AWS_S3":
		return "s3-" + bucket
	case "MINIO":
		return "minio-" + bucket
	case "CLOUDFLARE_R2":
		return "r2-" + bucket
	default:
		return "oss-" + bucket
	}
}

// BuildCloudDriver constructs a StorageDriver from cloud storage credentials.
func BuildCloudDriver(provider, endpoint, region, bucket, key, secret, prefix string) (driver.StorageDriver, error) {
	switch strings.ToUpper(provider) {
	case "ALIYUN_OSS":
		return aliyunoss.New(aliyunoss.Config{
			Endpoint:        endpoint,
			Region:          region,
			Bucket:          bucket,
			AccessKeyID:     key,
			AccessKeySecret: secret,
			Prefix:          prefix,
		})
	case "AWS_S3", "MINIO", "CLOUDFLARE_R2":
		return awss3.New(awss3.Config{
			Endpoint:        endpoint,
			Region:          region,
			Bucket:          bucket,
			AccessKeyID:     key,
			SecretAccessKey: secret,
			UsePathStyle:    true,
		}), nil
	default:
		return nil, errors.New("unsupported provider (expected ALIYUN_OSS, AWS_S3, MINIO, or CLOUDFLARE_R2)")
	}
}

// RestorePersistedCloudStorages re-registers external cloud storage nodes and drivers loaded from DB.
func RestorePersistedCloudStorages(cfgMgr *config.Manager, nodes *node.Manager, svc *migrator.Service) int {
	if cfgMgr == nil || nodes == nil || svc == nil {
		return 0
	}
	restored := 0
	for _, c := range cfgMgr.ListCredentials() {
		raw, err := cfgMgr.GetCredentialRaw(c.ID)
		if err != nil {
			continue
		}
		secret, err := cfgMgr.GetDecryptedSecret(c.ID)
		if err != nil {
			log.Printf("warn: decrypt storage credential %d (%s) failed: %v", c.ID, c.Name, err)
			continue
		}
		drv, err := BuildCloudDriver(raw.Provider, raw.Endpoint, raw.Region, raw.Bucket, raw.AccessKeyID, secret, "")
		if err != nil {
			log.Printf("warn: build cloud driver %d (%s) failed: %v", c.ID, c.Name, err)
			continue
		}
		nid := CloudNodeID(raw.Provider, raw.Bucket)
		var totalBytes int64 = 1024 * 1024 * 1024 * 1024
		if qRaw := strings.TrimSpace(cfgMgr.GetString("external_storage.quota_bytes." + nid)); qRaw != "" {
			if parsed, pErr := strconv.ParseInt(qRaw, 10, 64); pErr == nil && parsed > 0 {
				totalBytes = parsed
			}
		}
		if _, existsErr := nodes.Get(nid); existsErr != nil {
			nodes.Register(node.Node{
				ID:         nid,
				Name:       raw.Name,
				RoleMode:   node.RoleStorageOnly,
				DriverType: raw.Provider,
				Region:     raw.Region,
				Endpoint:   raw.Endpoint,
				DiskType:   node.DiskCloudObject,
				TotalBytes: totalBytes,
				FreeBytes:  totalBytes,
				MaxBWMbps:  1000,
			})
		}
		svc.RegisterDriver(nid, drv)
		restored++
	}
	return restored
}
