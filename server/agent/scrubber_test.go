package agent

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"os"
	"path/filepath"
	"testing"

	"github.com/liyuliang/meshimage/server/internal/driver"
	"github.com/liyuliang/meshimage/server/internal/driver/localcache"
)

func TestScrub_DetectsSilentBitRot(t *testing.T) {
	dir := t.TempDir()
	drv, err := localcache.New(dir, 1024*1024)
	if err != nil {
		t.Fatalf("New localcache: %v", err)
	}
	ctx := context.Background()

	good := []byte("healthy-image-bytes")
	bad := []byte("corrupted-later-bytes")
	gSum := sha256.Sum256(good)
	bSum := sha256.Sum256(bad)
	gHash := hex.EncodeToString(gSum[:])
	bHash := hex.EncodeToString(bSum[:])

	_ = drv.Put(ctx, gHash, bytes.NewReader(good), int64(len(good)), driver.ObjectMeta{})
	_ = drv.Put(ctx, bHash, bytes.NewReader(bad), int64(len(bad)), driver.ObjectMeta{})

	// Corrupt the second file directly on disk.
	corruptPath := filepath.Join(dir, bHash[:2], bHash[2:4], bHash)
	if err := os.WriteFile(corruptPath, []byte("bit-rot-damage"), 0o644); err != nil {
		t.Fatalf("corrupt file: %v", err)
	}

	rep, err := Scrub(ctx, dir)
	if err != nil {
		t.Fatalf("Scrub failed: %v", err)
	}
	if rep.ScannedCount != 2 || rep.HealthyCount != 1 || len(rep.CorruptedHashes) != 1 || rep.CorruptedHashes[0] != bHash {
		t.Fatalf("unexpected ScrubReport: %+v", rep)
	}
}
