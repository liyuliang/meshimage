package agent

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

// ScrubReport summarizes a local CAS silent-corruption verification pass.
type ScrubReport struct {
	ScannedCount    int      `json:"scanned_count"`
	HealthyCount    int      `json:"healthy_count"`
	CorruptedHashes []string `json:"corrupted_hashes"`
}

// Scrub walks rootDir, recomputes SHA-256 for every stored object file, and detects silent bit rot.
func Scrub(ctx context.Context, rootDir string) (ScrubReport, error) {
	var rep ScrubReport
	err := filepath.WalkDir(rootDir, func(path string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if entry.IsDir() || strings.HasPrefix(entry.Name(), ".tmp-") {
			return nil
		}
		expected := entry.Name()
		if len(expected) != 64 {
			return nil
		}

		rep.ScannedCount++
		f, err := os.Open(path)
		if err != nil {
			rep.CorruptedHashes = append(rep.CorruptedHashes, expected)
			return nil
		}
		h := sha256.New()
		_, copyErr := io.Copy(h, f)
		_ = f.Close()
		if copyErr != nil || hex.EncodeToString(h.Sum(nil)) != expected {
			rep.CorruptedHashes = append(rep.CorruptedHashes, expected)
			return nil
		}
		rep.HealthyCount++
		return nil
	})
	return rep, err
}
