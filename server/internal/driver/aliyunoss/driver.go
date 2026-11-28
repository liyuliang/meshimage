package aliyunoss

import (
	"context"
	"io"
	"time"

	"github.com/liyuliang/meshimage/server/internal/driver"
)

// Config holds Aliyun OSS connection parameters (secrets loaded from encrypted storage_credentials).
type Config struct {
	Endpoint        string
	Region          string
	Bucket          string
	AccessKeyID     string
	AccessKeySecret string
	Prefix          string
}

// Driver implements driver.StorageDriver for Aliyun OSS (Standard + Archive ~1min restore).
type Driver struct {
	cfg Config
}

// New creates an Aliyun OSS driver instance.
func New(cfg Config) *Driver {
	return &Driver{cfg: cfg}
}

func (d *Driver) Type() string { return "aliyun_oss" }

func (d *Driver) Put(_ context.Context, _ string, _ io.Reader, _ int64, _ driver.ObjectMeta) error {
	return driver.ErrUnsupported
}

func (d *Driver) Get(_ context.Context, _ string, _ *driver.ByteRange) (io.ReadCloser, driver.ObjectMeta, error) {
	return nil, driver.ObjectMeta{}, driver.ErrUnsupported
}

func (d *Driver) Stat(_ context.Context, _ string) (driver.ObjectMeta, error) {
	return driver.ObjectMeta{}, driver.ErrUnsupported
}

func (d *Driver) Delete(_ context.Context, _ string) error {
	return driver.ErrUnsupported
}

func (d *Driver) PresignPut(_ context.Context, _ string, _ string, _ time.Duration) (string, error) {
	return "", driver.ErrUnsupported
}

func (d *Driver) PresignGet(_ context.Context, _ string, _ time.Duration) (string, error) {
	return "", driver.ErrUnsupported
}

func (d *Driver) ProbeHealth(_ context.Context) (driver.NodeMetrics, error) {
	return driver.NodeMetrics{Healthy: true}, nil
}

func (d *Driver) ChangeStorageClass(_ context.Context, _ string, _ driver.StorageTier) error {
	return driver.ErrUnsupported
}

func (d *Driver) RestoreObject(_ context.Context, _ string, _ int, _ driver.RestoreSpeed) error {
	return driver.ErrUnsupported
}

func (d *Driver) GetRestoreStatus(_ context.Context, _ string) (driver.RestoreInfo, error) {
	return driver.RestoreInfo{Status: driver.RestoreNone}, driver.ErrUnsupported
}
