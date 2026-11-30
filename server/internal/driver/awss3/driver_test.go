package awss3

import (
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/liyuliang/meshimage/server/internal/driver"
)

func TestDriver_S3CompatibleOperations(t *testing.T) {
	store := make(map[string][]byte)
	var lastStorageClass string

	mux := http.NewServeMux()
	mux.HandleFunc("GET /mybucket", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	})
	mux.HandleFunc("PUT /mybucket/{key...}", func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") == "" {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		key := r.PathValue("key")
		if r.Header.Get("x-amz-copy-source") != "" {
			lastStorageClass = r.Header.Get("x-amz-storage-class")
			w.WriteHeader(http.StatusOK)
			return
		}
		b, _ := io.ReadAll(r.Body)
		store[key] = b
		w.Header().Set("ETag", `"etag123"`)
		w.WriteHeader(http.StatusOK)
	})
	mux.HandleFunc("HEAD /mybucket/{key...}", func(w http.ResponseWriter, r *http.Request) {
		b, ok := store[r.PathValue("key")]
		if !ok {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		w.Header().Set("Content-Length", "11")
		w.Header().Set("x-amz-restore", `ongoing-request="false"`)
		_ = b
		w.WriteHeader(http.StatusOK)
	})
	mux.HandleFunc("GET /mybucket/{key...}", func(w http.ResponseWriter, r *http.Request) {
		b, ok := store[r.PathValue("key")]
		if !ok {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		_, _ = w.Write(b)
	})
	mux.HandleFunc("POST /mybucket/{key...}", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusAccepted)
	})
	mux.HandleFunc("DELETE /mybucket/{key...}", func(w http.ResponseWriter, r *http.Request) {
		delete(store, r.PathValue("key"))
		w.WriteHeader(http.StatusNoContent)
	})

	srv := httptest.NewServer(mux)
	defer srv.Close()

	drv := New(Config{
		Endpoint:        srv.URL,
		Region:          "us-east-1",
		Bucket:          "mybucket",
		AccessKeyID:     "AKIA123",
		SecretAccessKey: "SECRET123",
		UsePathStyle:    true,
	})
	ctx := context.Background()

	if m, err := drv.ProbeHealth(ctx); err != nil || !m.Healthy {
		t.Fatalf("ProbeHealth failed: %+v err=%v", m, err)
	}
	if err := drv.Put(ctx, "a/b.jpg", bytes.NewReader([]byte("hello-s3-ok")), 11, driver.ObjectMeta{ContentType: "image/jpeg"}); err != nil {
		t.Fatalf("Put failed: %v", err)
	}
	if meta, err := drv.Stat(ctx, "a/b.jpg"); err != nil || meta.SizeBytes != 11 {
		t.Fatalf("Stat failed: %+v err=%v", meta, err)
	}
	rc, _, err := drv.Get(ctx, "a/b.jpg", nil)
	if err != nil {
		t.Fatalf("Get failed: %v", err)
	}
	got, _ := io.ReadAll(rc)
	_ = rc.Close()
	if string(got) != "hello-s3-ok" {
		t.Fatalf("Get mismatch: %q", got)
	}
	if err := drv.ChangeStorageClass(ctx, "a/b.jpg", driver.TierArchive); err != nil || lastStorageClass != "GLACIER_IR" {
		t.Fatalf("ChangeStorageClass failed: class=%s err=%v", lastStorageClass, err)
	}
	if err := drv.RestoreObject(ctx, "a/b.jpg", 3, driver.RestoreSpeedStandard); err != nil {
		t.Fatalf("RestoreObject failed: %v", err)
	}
	if info, err := drv.GetRestoreStatus(ctx, "a/b.jpg"); err != nil || info.Status != driver.RestoreRestored {
		t.Fatalf("GetRestoreStatus failed: %+v err=%v", info, err)
	}
	if urlStr, err := drv.PresignGet(ctx, "a/b.jpg", 5*time.Minute); err != nil || !strings.Contains(urlStr, "X-Amz-Signature=") {
		t.Fatalf("PresignGet failed: %s err=%v", urlStr, err)
	}
	if err := drv.Delete(ctx, "a/b.jpg"); err != nil {
		t.Fatalf("Delete failed: %v", err)
	}
	if _, err := drv.Stat(ctx, "a/b.jpg"); !errors.Is(err, driver.ErrNotFound) {
		t.Fatalf("expected ErrNotFound, got %v", err)
	}
}
