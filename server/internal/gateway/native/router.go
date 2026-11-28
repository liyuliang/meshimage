package native

import (
	"embed"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/liyuliang/meshimage/server/internal/app/album"
	"github.com/liyuliang/meshimage/server/internal/control/migrator"
	"github.com/liyuliang/meshimage/server/internal/control/node"
)

//go:embed ui/*.html
var uiFS embed.FS

// NewRouter builds the HTTP handler for the native REST gateway, node management, and album app endpoints.
func NewRouter(nodes *node.Manager, svc *migrator.Service, invites *node.InviteManager, apps ...*album.Service) http.Handler {
	mux := http.NewServeMux()
	if invites == nil {
		invites = node.NewInviteManager()
	}
	var appSvc *album.Service
	if len(apps) > 0 && apps[0] != nil {
		appSvc = apps[0]
	} else {
		appSvc = album.NewService()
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

	mux.HandleFunc("GET /{$}", serveUI("ui/index.html"))
	mux.HandleFunc("GET /objects", serveUI("ui/objects.html"))

	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})

	// Control plane: invite generation & invite-gated node registration
	mux.HandleFunc("POST /api/v1/nodes/invites", func(w http.ResponseWriter, r *http.Request) {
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

	mux.HandleFunc("GET /api/v1/nodes", func(w http.ResponseWriter, _ *http.Request) {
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
		res, err := svc.ReconcileReplicas(r.Context())
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, res)
	})

	// Data plane gateway: object upload, listing & region-aware download
	mux.HandleFunc("GET /api/v1/objects", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]any{"objects": svc.ListObjects()})
	})

	mux.HandleFunc("PUT /api/v1/objects", func(w http.ResponseWriter, r *http.Request) {
		replicas := 2
		if raw := r.URL.Query().Get("replicas"); raw != "" {
			if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
				replicas = parsed
			}
		}
		rec, err := svc.PutObject(r.Context(), r.Body, r.Header.Get("Content-Type"), r.URL.Query().Get("region"), replicas)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusCreated, rec)
	})

	mux.HandleFunc("GET /api/v1/objects/{hash}", func(w http.ResponseWriter, r *http.Request) {
		rc, meta, err := svc.GetObject(r.Context(), r.PathValue("hash"), r.URL.Query().Get("region"))
		if err != nil {
			status := http.StatusInternalServerError
			if errors.Is(err, migrator.ErrObjectNotFound) {
				status = http.StatusNotFound
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		defer rc.Close()

		if meta.ContentType != "" {
			w.Header().Set("Content-Type", meta.ContentType)
		}
		w.Header().Set("Content-Length", strconv.FormatInt(meta.SizeBytes, 10))
		_, _ = writeStream(w, rc)
	})

	// App plane: users, groups, backup, delta sync, similar clustering, delete & archive restore
	mux.HandleFunc("POST /app/v1/auth/users", func(w http.ResponseWriter, r *http.Request) {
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
			Hashes []string `json:"hashes"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"existing": appSvc.BatchCheck(req.Hashes)})
	})

	mux.HandleFunc("POST /app/v1/backup/commit", func(w http.ResponseWriter, r *http.Request) {
		var req album.CommitRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		asset, err := appSvc.CommitAsset(req)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusCreated, asset)
	})

	mux.HandleFunc("GET /app/v1/albums/sync", func(w http.ResponseWriter, r *http.Request) {
		uid, _ := strconv.ParseInt(r.URL.Query().Get("user_id"), 10, 64)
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
		writeJSON(w, http.StatusOK, map[string]any{"assets": assets})
	})

	mux.HandleFunc("GET /app/v1/albums/similar-groups", func(w http.ResponseWriter, r *http.Request) {
		uid, _ := strconv.ParseInt(r.URL.Query().Get("user_id"), 10, 64)
		writeJSON(w, http.StatusOK, map[string]any{"groups": appSvc.FindSimilarGroups(uid)})
	})

	mux.HandleFunc("POST /app/v1/assets/batch-delete", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			ActorID  int64   `json:"actor_id"`
			AssetIDs []int64 `json:"asset_ids"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		imm, del := appSvc.BatchDelete(req.ActorID, req.AssetIDs, time.Now().UTC())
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
		asset, err := appSvc.RequestRestore(req.ActorID, aid)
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

	return mux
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
