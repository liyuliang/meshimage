package meshagent

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/liyuliang/meshimage/server/internal/driver"
)

// Driver communicates with a remote MeshImage Storage Agent over HTTP.
type Driver struct {
	endpoint string
	client   *http.Client
}

// New creates a MeshAgentDriver targeting the agent's HTTP endpoint.
func New(endpoint string) *Driver {
	return &Driver{
		endpoint: strings.TrimRight(endpoint, "/"),
		client: &http.Client{
			Timeout: 60 * time.Second,
		},
	}
}

func (d *Driver) Type() string { return "mesh_agent" }

func (d *Driver) Put(ctx context.Context, key string, r io.Reader, size int64, meta driver.ObjectMeta) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodPut, d.endpoint+"/cas/v1/objects/"+key, r)
	if err != nil {
		return err
	}
	if size >= 0 {
		req.ContentLength = size
	}
	if meta.ContentType != "" {
		req.Header.Set("Content-Type", meta.ContentType)
	}
	resp, err := d.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return fmt.Errorf("agent put failed (%d): %s", resp.StatusCode, strings.TrimSpace(string(msg)))
	}
	return nil
}

func (d *Driver) Get(ctx context.Context, key string, _ *driver.ByteRange) (io.ReadCloser, driver.ObjectMeta, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, d.endpoint+"/cas/v1/objects/"+key, nil)
	if err != nil {
		return nil, driver.ObjectMeta{}, err
	}
	resp, err := d.client.Do(req)
	if err != nil {
		return nil, driver.ObjectMeta{}, err
	}
	if resp.StatusCode == http.StatusNotFound {
		_ = resp.Body.Close()
		return nil, driver.ObjectMeta{}, driver.ErrNotFound
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		_ = resp.Body.Close()
		return nil, driver.ObjectMeta{}, fmt.Errorf("agent get failed (%d)", resp.StatusCode)
	}
	size, _ := strconv.ParseInt(resp.Header.Get("Content-Length"), 10, 64)
	return resp.Body, driver.ObjectMeta{
		Key:         key,
		SizeBytes:   size,
		ContentType: resp.Header.Get("Content-Type"),
		Tier:        driver.TierStandard,
	}, nil
}

func (d *Driver) Stat(ctx context.Context, key string) (driver.ObjectMeta, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodHead, d.endpoint+"/cas/v1/objects/"+key, nil)
	if err != nil {
		return driver.ObjectMeta{}, err
	}
	resp, err := d.client.Do(req)
	if err != nil {
		return driver.ObjectMeta{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		return driver.ObjectMeta{}, driver.ErrNotFound
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return driver.ObjectMeta{}, fmt.Errorf("agent head failed (%d)", resp.StatusCode)
	}
	size, _ := strconv.ParseInt(resp.Header.Get("Content-Length"), 10, 64)
	return driver.ObjectMeta{
		Key:       key,
		SizeBytes: size,
		Tier:      driver.TierStandard,
	}, nil
}

func (d *Driver) Delete(ctx context.Context, key string) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodDelete, d.endpoint+"/cas/v1/objects/"+key, nil)
	if err != nil {
		return err
	}
	resp, err := d.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent && resp.StatusCode != http.StatusOK {
		return fmt.Errorf("agent delete failed (%d)", resp.StatusCode)
	}
	return nil
}

func (d *Driver) PresignPut(_ context.Context, _ string, _ string, _ time.Duration) (string, error) {
	return "", driver.ErrUnsupported
}

func (d *Driver) PresignGet(_ context.Context, _ string, _ time.Duration) (string, error) {
	return "", driver.ErrUnsupported
}

func (d *Driver) ProbeHealth(ctx context.Context) (driver.NodeMetrics, error) {
	start := time.Now()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, d.endpoint+"/cas/v1/health", nil)
	if err != nil {
		return driver.NodeMetrics{}, err
	}
	resp, err := d.client.Do(req)
	if err != nil {
		return driver.NodeMetrics{Healthy: false}, err
	}
	defer resp.Body.Close()

	var m driver.NodeMetrics
	if err := json.NewDecoder(resp.Body).Decode(&m); err != nil {
		return driver.NodeMetrics{Healthy: false}, err
	}
	m.LatencyMs = time.Since(start).Milliseconds()
	return m, nil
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
