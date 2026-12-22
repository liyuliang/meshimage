package localcache

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/liyuliang/meshimage/server/internal/driver"
)

var ErrQuotaExceeded = errors.New("node disk quota exceeded")

// Driver stores objects on local disk in a content-addressed directory tree.
// Suitable for CACHE_ONLY nodes (e.g. lightweight control-plane thumbnail cache) and local CAS testing.
type Driver struct {
	rootDir    string
	quotaBytes int64
	mu         sync.Mutex
}

// New creates a local disk driver rooted at rootDir.
func New(rootDir string, quotaBytes int64) (*Driver, error) {
	if err := os.MkdirAll(rootDir, 0o755); err != nil {
		return nil, fmt.Errorf("create root dir: %w", err)
	}
	return &Driver{rootDir: rootDir, quotaBytes: quotaBytes}, nil
}

func (d *Driver) Type() string { return "local_cache" }

func (d *Driver) objectPath(key string) string {
	parts := strings.FieldsFunc(filepath.ToSlash(key), func(r rune) bool { return r == '/' })
	safe := make([]string, 0, len(parts))
	for _, p := range parts {
		if p == "" || p == "." || p == ".." {
			continue
		}
		safe = append(safe, p)
	}
	clean := strings.Join(safe, "/")
	if strings.Contains(clean, "/") {
		return filepath.Join(d.rootDir, filepath.FromSlash(clean))
	}
	if len(clean) >= 4 {
		return filepath.Join(d.rootDir, clean[:2], clean[2:4], clean)
	}
	return filepath.Join(d.rootDir, clean)
}

func (d *Driver) usedBytesLocked() (int64, error) {
	var total int64
	err := filepath.WalkDir(d.rootDir, func(_ string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if entry.IsDir() {
			return nil
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		total += info.Size()
		return nil
	})
	return total, err
}

func (d *Driver) Put(_ context.Context, key string, r io.Reader, size int64, _ driver.ObjectMeta) error {
	d.mu.Lock()
	defer d.mu.Unlock()

	if d.quotaBytes > 0 && size > 0 {
		used, err := d.usedBytesLocked()
		if err != nil {
			return err
		}
		if used+size > d.quotaBytes {
			return ErrQuotaExceeded
		}
	}

	target := d.objectPath(key)
	if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(target), ".tmp-*")
	if err != nil {
		return err
	}
	tmpPath := tmp.Name()
	defer func() {
		_ = tmp.Close()
		_ = os.Remove(tmpPath)
	}()

	h := sha256.New()
	if _, err := io.Copy(io.MultiWriter(tmp, h), r); err != nil {
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	_ = hex.EncodeToString(h.Sum(nil))
	return os.Rename(tmpPath, target)
}

func (d *Driver) Get(_ context.Context, key string, rangeOpt *driver.ByteRange) (io.ReadCloser, driver.ObjectMeta, error) {
	target := d.objectPath(key)
	f, err := os.Open(target)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, driver.ObjectMeta{}, driver.ErrNotFound
		}
		return nil, driver.ObjectMeta{}, err
	}
	info, err := f.Stat()
	if err != nil {
		_ = f.Close()
		return nil, driver.ObjectMeta{}, err
	}
	if rangeOpt != nil && rangeOpt.Offset > 0 {
		if _, err := f.Seek(rangeOpt.Offset, io.SeekStart); err != nil {
			_ = f.Close()
			return nil, driver.ObjectMeta{}, err
		}
	}
	return f, driver.ObjectMeta{
		Key:       key,
		SizeBytes: info.Size(),
		Tier:      driver.TierHotSSD,
	}, nil
}

func (d *Driver) Stat(_ context.Context, key string) (driver.ObjectMeta, error) {
	info, err := os.Stat(d.objectPath(key))
	if err != nil {
		if os.IsNotExist(err) {
			return driver.ObjectMeta{}, driver.ErrNotFound
		}
		return driver.ObjectMeta{}, err
	}
	return driver.ObjectMeta{
		Key:       key,
		SizeBytes: info.Size(),
		Tier:      driver.TierHotSSD,
	}, nil
}

func (d *Driver) Delete(_ context.Context, key string) error {
	err := os.Remove(d.objectPath(key))
	if os.IsNotExist(err) {
		return nil
	}
	return err
}

func (d *Driver) PresignPut(_ context.Context, _ string, _ string, _ time.Duration) (string, error) {
	return "", driver.ErrUnsupported
}

func (d *Driver) PresignGet(_ context.Context, _ string, _ time.Duration) (string, error) {
	return "", driver.ErrUnsupported
}

func (d *Driver) ProbeHealth(_ context.Context) (driver.NodeMetrics, error) {
	d.mu.Lock()
	used, err := d.usedBytesLocked()
	d.mu.Unlock()
	if err != nil {
		return driver.NodeMetrics{Healthy: false}, err
	}
	var free int64
	if d.quotaBytes > used {
		free = d.quotaBytes - used
	}
	return driver.NodeMetrics{
		Healthy:    true,
		TotalBytes: d.quotaBytes,
		UsedBytes:  used,
		FreeBytes:  free,
	}, nil
}

func (d *Driver) ChangeStorageClass(_ context.Context, _ string, _ driver.StorageTier) error {
	return driver.ErrUnsupported
}

func (d *Driver) RestoreObject(_ context.Context, _ string, _ int, _ driver.RestoreSpeed) error {
	return nil
}

func (d *Driver) GetRestoreStatus(_ context.Context, _ string) (driver.RestoreInfo, error) {
	return driver.RestoreInfo{Status: driver.RestoreRestored}, nil
}
