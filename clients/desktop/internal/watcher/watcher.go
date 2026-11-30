package watcher

import (
	"crypto/sha256"
	"encoding/hex"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
)

// ScannedFile represents a local photo/video discovered in a watched desktop folder.
type ScannedFile struct {
	Path      string
	Name      string
	SizeBytes int64
	SHA256    string
}

var supportedExts = map[string]bool{
	".jpg": true, ".jpeg": true, ".png": true, ".webp": true,
	".heic": true, ".heif": true, ".gif": true, ".mov": true, ".mp4": true,
}

// ScanFolder walks rootDir and hashes all supported media files.
func ScanFolder(rootDir string) ([]ScannedFile, error) {
	var files []ScannedFile
	err := filepath.WalkDir(rootDir, func(path string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if entry.IsDir() {
			return nil
		}
		ext := strings.ToLower(filepath.Ext(entry.Name()))
		if !supportedExts[ext] {
			return nil
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		f, err := os.Open(path)
		if err != nil {
			return err
		}
		h := sha256.New()
		_, copyErr := io.Copy(h, f)
		_ = f.Close()
		if copyErr != nil {
			return copyErr
		}
		files = append(files, ScannedFile{
			Path:      path,
			Name:      entry.Name(),
			SizeBytes: info.Size(),
			SHA256:    hex.EncodeToString(h.Sum(nil)),
		})
		return nil
	})
	return files, err
}
