package meshagent

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/liyuliang/meshimage/server/internal/driver"
)

func TestDriver_StatGetErrorPathsAndProbeHealth(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /cas/v1/health", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("bad") == "1" {
			_, _ = w.Write([]byte("{bad-json"))
			return
		}
		_, _ = w.Write([]byte(`{"Healthy":true,"TotalBytes":1024,"FreeBytes":512}`))
	})
	mux.HandleFunc("HEAD /cas/v1/objects/abc", func(w http.ResponseWriter, _ *http.Request) {
		w.Header().Set("Content-Length", "42")
		w.WriteHeader(http.StatusOK)
	})
	mux.HandleFunc("HEAD /cas/v1/objects/missing", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNotFound)
	})
	mux.HandleFunc("PUT /cas/v1/objects/fail", func(w http.ResponseWriter, _ *http.Request) {
		http.Error(w, "disk full", http.StatusInsufficientStorage)
	})
	mux.HandleFunc("GET /cas/v1/objects/err500", func(w http.ResponseWriter, _ *http.Request) {
		http.Error(w, "io error", http.StatusInternalServerError)
	})
	mux.HandleFunc("DELETE /cas/v1/objects/faildel", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	})

	srv := httptest.NewServer(mux)
	defer srv.Close()

	drv := New(srv.URL)
	ctx := context.Background()

	meta, err := drv.Stat(ctx, "abc")
	if err != nil || meta.SizeBytes != 42 {
		t.Fatalf("Stat failed: meta=%+v err=%v", meta, err)
	}
	if _, err := drv.Stat(ctx, "missing"); !errors.Is(err, driver.ErrNotFound) {
		t.Fatalf("expected ErrNotFound, got %v", err)
	}
	if err := drv.Put(ctx, "fail", bytes.NewReader([]byte("x")), 1, driver.ObjectMeta{}); err == nil {
		t.Fatalf("expected Put error on 507")
	}
	if _, _, err := drv.Get(ctx, "err500", nil); err == nil {
		t.Fatalf("expected Get error on 500")
	}
	if err := drv.Delete(ctx, "faildel"); err == nil {
		t.Fatalf("expected Delete error on 500")
	}
	if m, err := drv.ProbeHealth(ctx); err != nil || !m.Healthy || m.TotalBytes != 1024 {
		t.Fatalf("ProbeHealth failed: m=%+v err=%v", m, err)
	}

	badDrv := New(srv.URL + "/bad")
	if _, err := badDrv.ProbeHealth(ctx); err == nil {
		t.Fatalf("expected ProbeHealth JSON/404 error")
	}
	if _, err := drv.PresignPut(ctx, "k", "image/png", time.Minute); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported for PresignPut")
	}
	if _, err := drv.PresignGet(ctx, "k", time.Minute); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported for PresignGet")
	}
	if err := drv.ChangeStorageClass(ctx, "k", driver.TierArchive); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported for ChangeStorageClass")
	}
	if info, err := drv.GetRestoreStatus(ctx, "k"); err != nil || info.Status != driver.RestoreRestored {
		t.Fatalf("unexpected GetRestoreStatus: %+v err=%v", info, err)
	}
	_ = io.Discard
}
