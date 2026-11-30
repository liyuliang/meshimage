package syncer

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestClient_RunOnce_PushAndPull(t *testing.T) {
	var uploaded bool
	var committed bool
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodPost && r.URL.Path == "/app/v1/auth/login":
			_ = json.NewEncoder(w).Encode(map[string]string{"token": "test-jwt"})
		case r.Method == http.MethodPost && r.URL.Path == "/app/v1/backup/batch-check":
			_ = json.NewEncoder(w).Encode(map[string]any{"existing": []string{}})
		case r.Method == http.MethodPost && r.URL.Path == "/app/v1/backup/upload-init":
			_ = json.NewEncoder(w).Encode(map[string]any{"upload_path": "/api/v1/objects?replicas=2"})
		case r.Method == http.MethodPut && r.URL.Path == "/api/v1/objects":
			_, _ = io.ReadAll(r.Body)
			uploaded = true
			_ = json.NewEncoder(w).Encode(map[string]string{"status": "ok"})
		case r.Method == http.MethodPost && r.URL.Path == "/app/v1/backup/commit":
			committed = true
			w.WriteHeader(http.StatusCreated)
			_ = json.NewEncoder(w).Encode(map[string]any{"id": 1})
		case r.Method == http.MethodGet && r.URL.Path == "/app/v1/albums/sync":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"assets": []map[string]any{
					{"id": 10, "original_filename": "remote.jpg", "storage_tier": "STANDARD", "restore_status": "NONE"},
					{"id": 11, "original_filename": "cold.jpg", "storage_tier": "ARCHIVE", "restore_status": "NONE"},
				},
			})
		case r.Method == http.MethodGet && r.URL.Path == "/media/v1/assets/10/original":
			_, _ = w.Write([]byte("remote-image-bytes"))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer srv.Close()

	tmp := t.TempDir()
	watchDir := filepath.Join(tmp, "watch")
	dlDir := filepath.Join(tmp, "download")
	if err := os.MkdirAll(watchDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(watchDir, "photo.jpg"), []byte("local-photo"), 0o644); err != nil {
		t.Fatal(err)
	}

	c := NewClient(Config{
		ServerURL:   srv.URL,
		UserID:      1,
		Username:    "desktop-user",
		WatchDir:    watchDir,
		DownloadDir: dlDir,
		StateFile:   filepath.Join(tmp, "state.json"),
	})
	res, err := c.RunOnce(context.Background(), true)
	if err != nil {
		t.Fatalf("RunOnce failed: %v", err)
	}
	if !uploaded || !committed {
		t.Fatalf("expected upload and commit to run, uploaded=%v committed=%v", uploaded, committed)
	}
	if res.Scanned != 1 || res.Uploaded != 1 || res.Downloaded != 1 || res.ArchiveSkip != 1 {
		t.Fatalf("unexpected sync result: %+v", res)
	}
	got, err := os.ReadFile(filepath.Join(dlDir, "remote.jpg"))
	if err != nil || string(got) != "remote-image-bytes" {
		t.Fatalf("unexpected downloaded file: err=%v content=%q", err, string(got))
	}
}
