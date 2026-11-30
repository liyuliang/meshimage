package aliyunoss

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/liyuliang/meshimage/server/internal/control/config"
	"github.com/liyuliang/meshimage/server/internal/driver"
)

func TestDriver_ConfigValidation(t *testing.T) {
	if _, err := New(Config{}); err == nil {
		t.Fatalf("expected error for empty config")
	}
}

// TestDriver_LiveOSSConnectivity tests real Aliyun OSS connectivity using config.yaml if present.
// Strictly uses a tiny 36-byte payload (< 10MB) and cleans up the test object afterwards.
func TestDriver_LiveOSSConnectivity(t *testing.T) {
	cfgPath := filepath.Join("..", "..", "..", "..", "config.yaml")
	yamlCfg, err := config.LoadYAMLConfig(cfgPath)
	if err != nil {
		if os.IsNotExist(err) {
			t.Skip("config.yaml not present; skipping live OSS connectivity test")
		}
		t.Fatalf("load config.yaml: %v", err)
	}
	if yamlCfg.OSS.Key == "" || yamlCfg.OSS.Secret == "" || yamlCfg.OSS.Endpoint == "" || yamlCfg.OSS.Bucket == "" {
		t.Skip("incomplete OSS config in config.yaml")
	}

	drv, err := New(Config{
		Endpoint:        yamlCfg.OSS.Endpoint,
		Region:          yamlCfg.OSS.Region,
		Bucket:          yamlCfg.OSS.Bucket,
		AccessKeyID:     yamlCfg.OSS.Key,
		AccessKeySecret: yamlCfg.OSS.Secret,
		Prefix:          "meshimage-test",
	})
	if err != nil {
		t.Fatalf("New OSS driver failed: %v", err)
	}

	ctx := context.Background()
	metrics, err := drv.ProbeHealth(ctx)
	if err != nil || !metrics.Healthy {
		t.Fatalf("OSS ProbeHealth failed: metrics=%+v err=%v", metrics, err)
	}
	t.Logf("OSS ProbeHealth OK: latency=%dms", metrics.LatencyMs)

	key := "connectivity-check-" + time.Now().UTC().Format("20060102T150405Z") + ".txt"
	payload := []byte("meshimage-oss-connectivity-ok-36byte")
	if err := drv.Put(ctx, key, bytes.NewReader(payload), int64(len(payload)), driver.ObjectMeta{
		Key:         key,
		ContentType: "text/plain",
	}); err != nil {
		t.Fatalf("OSS Put failed: %v", err)
	}
	t.Cleanup(func() {
		_ = drv.Delete(context.Background(), key)
	})

	meta, err := drv.Stat(ctx, key)
	if err != nil || meta.SizeBytes != int64(len(payload)) {
		t.Fatalf("OSS Stat failed: meta=%+v err=%v", meta, err)
	}

	rc, _, err := drv.Get(ctx, key, nil)
	if err != nil {
		t.Fatalf("OSS Get failed: %v", err)
	}
	got, _ := io.ReadAll(rc)
	_ = rc.Close()
	if !bytes.Equal(got, payload) {
		t.Fatalf("OSS Get mismatch: got %q", got)
	}

	presignGet, err := drv.PresignGet(ctx, key, 5*time.Minute)
	if err != nil || presignGet == "" {
		t.Fatalf("OSS PresignGet failed: %v", err)
	}
	presignPut, err := drv.PresignPut(ctx, key, "text/plain", 5*time.Minute)
	if err != nil || presignPut == "" {
		t.Fatalf("OSS PresignPut failed: %v", err)
	}

	if err := drv.Delete(ctx, key); err != nil {
		t.Fatalf("OSS Delete failed: %v", err)
	}
	if _, err := drv.Stat(ctx, key); !errors.Is(err, driver.ErrNotFound) {
		t.Fatalf("expected ErrNotFound after delete, got %v", err)
	}
}
