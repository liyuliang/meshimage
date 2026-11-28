package localcache

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"testing"

	"github.com/liyuliang/meshimage/server/internal/driver"
)

func TestDriver_PutGetStatRangeDelete(t *testing.T) {
	drv, err := New(t.TempDir(), 1024*1024)
	if err != nil {
		t.Fatalf("New failed: %v", err)
	}
	ctx := context.Background()

	payload := []byte("0123456789abcdefghijklmnopqrstuvwxyz")
	sum := sha256.Sum256(payload)
	key := hex.EncodeToString(sum[:])

	if err := drv.Put(ctx, key, bytes.NewReader(payload), int64(len(payload)), driver.ObjectMeta{
		Key:         key,
		ContentType: "image/webp",
	}); err != nil {
		t.Fatalf("Put failed: %v", err)
	}

	meta, err := drv.Stat(ctx, key)
	if err != nil || meta.SizeBytes != int64(len(payload)) {
		t.Fatalf("Stat failed: meta=%+v err=%v", meta, err)
	}

	rc, _, err := drv.Get(ctx, key, &driver.ByteRange{Offset: 10})
	if err != nil {
		t.Fatalf("Get with offset failed: %v", err)
	}
	got, _ := io.ReadAll(rc)
	_ = rc.Close()
	if string(got) != "abcdefghijklmnopqrstuvwxyz" {
		t.Fatalf("unexpected ranged read: %q", got)
	}

	if err := drv.ChangeStorageClass(ctx, key, driver.TierArchive); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported, got %v", err)
	}

	if err := drv.Delete(ctx, key); err != nil {
		t.Fatalf("Delete failed: %v", err)
	}
	if _, err := drv.Stat(ctx, key); !errors.Is(err, driver.ErrNotFound) {
		t.Fatalf("expected ErrNotFound after delete, got %v", err)
	}
}

func TestDriver_EnforcesDiskQuota(t *testing.T) {
	drv, err := New(t.TempDir(), 50) // 50-byte quota
	if err != nil {
		t.Fatalf("New failed: %v", err)
	}
	ctx := context.Background()

	p1 := bytes.Repeat([]byte("a"), 30)
	h1 := sha256.Sum256(p1)
	if err := drv.Put(ctx, hex.EncodeToString(h1[:]), bytes.NewReader(p1), 30, driver.ObjectMeta{}); err != nil {
		t.Fatalf("first Put within quota failed: %v", err)
	}

	p2 := bytes.Repeat([]byte("b"), 25)
	h2 := sha256.Sum256(p2)
	if err := drv.Put(ctx, hex.EncodeToString(h2[:]), bytes.NewReader(p2), 25, driver.ObjectMeta{}); !errors.Is(err, ErrQuotaExceeded) {
		t.Fatalf("expected ErrQuotaExceeded, got %v", err)
	}

	metrics, err := drv.ProbeHealth(ctx)
	if err != nil || metrics.UsedBytes != 30 || metrics.FreeBytes != 20 {
		t.Fatalf("unexpected health metrics: %+v err=%v", metrics, err)
	}
}
