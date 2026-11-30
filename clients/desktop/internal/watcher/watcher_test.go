package watcher

import (
	"os"
	"path/filepath"
	"testing"
)

func TestScanFolder_FiltersAndHashesMedia(t *testing.T) {
	dir := t.TempDir()
	_ = os.WriteFile(filepath.Join(dir, "vacation.heic"), []byte("heic-bytes"), 0o644)
	_ = os.WriteFile(filepath.Join(dir, "notes.txt"), []byte("ignore-me"), 0o644)

	files, err := ScanFolder(dir)
	if err != nil {
		t.Fatalf("ScanFolder failed: %v", err)
	}
	if len(files) != 1 || files[0].Name != "vacation.heic" || len(files[0].SHA256) != 64 {
		t.Fatalf("unexpected scanned files: %+v", files)
	}
}
