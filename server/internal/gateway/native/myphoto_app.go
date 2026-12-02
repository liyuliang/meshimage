package native

import (
	"net/http"
	"strconv"

	"github.com/liyuliang/meshimage/server/internal/app/album"
)

// registerMyPhotoAppExtensions mounts MyPhoto upper-layer application endpoints
// strictly isolated from the underlying MeshImage storage base (/api/v1/*).
func registerMyPhotoAppExtensions(
	mux *http.ServeMux,
	appSvc *album.Service,
	resolveActorID func(*http.Request, int64) int64,
) {
	// Smart album categories summary (相机 / 视频 / 截图 / 人物 / 地点 / 文档 / 卡证 / 自拍)
	mux.HandleFunc("GET /app/v1/albums/categories", func(w http.ResponseWriter, r *http.Request) {
		uid, _ := strconv.ParseInt(r.URL.Query().Get("user_id"), 10, 64)
		uid = resolveActorID(r, uid)
		writeJSON(w, http.StatusOK, map[string]any{
			"categories": appSvc.GetAlbumCategories(uid),
		})
	})

	// Explicitly expose architectural layer boundary metadata between MeshImage Base and MyPhoto App.
	mux.HandleFunc("GET /app/v1/meta/architecture", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]any{
			"base_layer": map[string]string{
				"name": "MeshImage",
				"role": "Distributed content-addressed object storage base (nodes, scheduler, migrator, S3/OSS/driver pool)",
			},
			"application_layer": map[string]string{
				"name": "MyPhoto",
				"role": "Upper-layer smart cloud album app (metadata, timeline, 8 smart album categories, sharing, quotas)",
			},
		})
	})
}
