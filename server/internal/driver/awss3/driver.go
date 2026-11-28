package awss3

import (
	"context"
	"io"
	"time"

	"github.com/liyuliang/meshimage/server/internal/driver"
)

// Config holds S3-compatible connection parameters (AWS S3, MinIO, R2, etc.).
type Config struct {
	Endpoint        string
	Region          string
	Bucket          string
	AccessKeyID     string
	SecretAccessKey string
	UsePathStyle    bool
}

// Driver implements driver.StorageDriver for S3-compatible object stores.
type Driver struct {
	cfg Config
}

// New creates an S3-compatible driver instance.
func New(cfg Config) *Driver {
	return &Driver{cfg: cfg}
}

func (d *Driver) Type() string { return "aws_s3" }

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
