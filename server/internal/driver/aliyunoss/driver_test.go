package aliyunoss

import (
	"bytes"
	"context"
	"errors"
	"testing"
	"time"

	"github.com/liyuliang/meshimage/server/internal/driver"
)

func TestDriverStub_ReturnsErrUnsupported(t *testing.T) {
	drv := New(Config{Bucket: "test-bucket", Region: "cn-hangzhou"})
	ctx := context.Background()

	if drv.Type() != "aliyun_oss" {
		t.Fatalf("unexpected type: %s", drv.Type())
	}
	if err := drv.Put(ctx, "k", bytes.NewReader([]byte("x")), 1, driver.ObjectMeta{}); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported for Put, got %v", err)
	}
	if _, _, err := drv.Get(ctx, "k", nil); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported for Get, got %v", err)
	}
	if _, err := drv.Stat(ctx, "k"); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported for Stat, got %v", err)
	}
	if err := drv.Delete(ctx, "k"); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported for Delete, got %v", err)
	}
	if _, err := drv.PresignPut(ctx, "k", "image/jpeg", time.Minute); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported for PresignPut, got %v", err)
	}
	if _, err := drv.PresignGet(ctx, "k", time.Minute); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported for PresignGet, got %v", err)
	}
	if err := drv.ChangeStorageClass(ctx, "k", driver.TierArchive); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported for ChangeStorageClass, got %v", err)
	}
	if err := drv.RestoreObject(ctx, "k", 3, driver.RestoreSpeedStandard); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported for RestoreObject, got %v", err)
	}
	if _, err := drv.GetRestoreStatus(ctx, "k"); !errors.Is(err, driver.ErrUnsupported) {
		t.Fatalf("expected ErrUnsupported for GetRestoreStatus, got %v", err)
	}
	if m, err := drv.ProbeHealth(ctx); err != nil || !m.Healthy {
		t.Fatalf("expected healthy probe stub, got %+v err=%v", m, err)
	}
}
