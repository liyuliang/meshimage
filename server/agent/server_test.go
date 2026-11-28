package agent

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/liyuliang/meshimage/server/internal/driver"
	"github.com/liyuliang/meshimage/server/internal/driver/localcache"
	"github.com/liyuliang/meshimage/server/internal/driver/meshagent"
)

func TestSimulatedNode_PutVerifyHashGetStatDeleteHealth(t *testing.T) {
	store, err := localcache.New(t.TempDir(), 50*1024*1024)
	if err != nil {
		t.Fatalf("init localcache: %v", err)
	}
	srv := httptest.NewServer(NewServer(store))
	defer srv.Close()

	drv := meshagent.New(srv.URL)
	ctx := context.Background()

	metrics, err := drv.ProbeHealth(ctx)
	if err != nil || !metrics.Healthy {
		t.Fatalf("expected healthy simulated node, got metrics=%+v err=%v", metrics, err)
	}

	payload := []byte("simulated-iphone-heic-photo-bytes")
	sum := sha256.Sum256(payload)
	hash := hex.EncodeToString(sum[:])

	// 1. Mismatched SHA-256 must be rejected by the agent.
	badHash := strings.Repeat("0", 64)
	if err := drv.Put(ctx, badHash, bytes.NewReader(payload), int64(len(payload)), driver.ObjectMeta{
		Key:         badHash,
		ContentType: "image/heic",
	}); err == nil {
		t.Fatalf("expected sha256 mismatch error from agent")
	}

	// 2. Valid SHA-256 upload succeeds and is readable.
	if err := drv.Put(ctx, hash, bytes.NewReader(payload), int64(len(payload)), driver.ObjectMeta{
		Key:         hash,
		ContentType: "image/heic",
	}); err != nil {
		t.Fatalf("Put via meshagent failed: %v", err)
	}

	rc, meta, err := drv.Get(ctx, hash, nil)
	if err != nil {
		t.Fatalf("Get via meshagent failed: %v", err)
	}
	got, _ := io.ReadAll(rc)
	_ = rc.Close()
	if !bytes.Equal(got, payload) || meta.SizeBytes != int64(len(payload)) {
		t.Fatalf("unexpected get result: len=%d meta=%+v", len(got), meta)
	}

	if err := drv.Delete(ctx, hash); err != nil {
		t.Fatalf("Delete via meshagent failed: %v", err)
	}
	if _, _, err := drv.Get(ctx, hash, nil); !errors.Is(err, driver.ErrNotFound) {
		t.Fatalf("expected ErrNotFound after delete, got %v", err)
	}
}
