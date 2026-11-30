package cache

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"testing"

	"github.com/liyuliang/meshimage/server/internal/driver"
	"github.com/liyuliang/meshimage/server/internal/driver/localcache"
)

func hashOf(b []byte) string {
	s := sha256.Sum256(b)
	return hex.EncodeToString(s[:])
}

func TestLRUCache_HitPromotionAndEviction(t *testing.T) {
	drv, err := localcache.New(t.TempDir(), 1024)
	if err != nil {
		t.Fatalf("localcache New failed: %v", err)
	}
	c := NewLRUCache(20, drv) // 20-byte cache quota
	ctx := context.Background()

	d1 := bytes.Repeat([]byte("a"), 10)
	d2 := bytes.Repeat([]byte("b"), 10)
	d3 := bytes.Repeat([]byte("c"), 10)
	k1, k2, k3 := hashOf(d1), hashOf(d2), hashOf(d3)

	if err := c.Put(ctx, k1, bytes.NewReader(d1), 10, "image/webp"); err != nil {
		t.Fatalf("Put k1: %v", err)
	}
	if err := c.Put(ctx, k2, bytes.NewReader(d2), 10, "image/webp"); err != nil {
		t.Fatalf("Put k2: %v", err)
	}

	// Access k1 so k2 becomes LRU.
	rc, _, err := c.Get(ctx, k1)
	if err != nil {
		t.Fatalf("Get k1: %v", err)
	}
	_, _ = io.ReadAll(rc)
	_ = rc.Close()

	// Insert k3 (10B) -> total 30B > 20B quota -> evicts k2.
	if err := c.Put(ctx, k3, bytes.NewReader(d3), 10, "image/webp"); err != nil {
		t.Fatalf("Put k3: %v", err)
	}

	if _, _, err := c.Get(ctx, k2); !errors.Is(err, driver.ErrNotFound) {
		t.Fatalf("expected k2 to be evicted, got %v", err)
	}
	st := c.Stats()
	if st.Hits != 1 || st.Misses != 1 || st.Evictions != 1 || st.UsedBytes != 20 {
		t.Fatalf("unexpected LRU stats: %+v", st)
	}
}
