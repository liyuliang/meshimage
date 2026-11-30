package aliyunoss

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/aliyun/aliyun-oss-go-sdk/oss"
	"github.com/liyuliang/meshimage/server/internal/driver"
)

// Config holds Aliyun OSS connection parameters.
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
	cfg    Config
	client *oss.Client
	bucket *oss.Bucket
}

// New creates an Aliyun OSS driver instance.
func New(cfg Config) (*Driver, error) {
	if cfg.Endpoint == "" || cfg.Bucket == "" || cfg.AccessKeyID == "" || cfg.AccessKeySecret == "" {
		return nil, errors.New("aliyunoss: endpoint, bucket, accessKeyID, and accessKeySecret are required")
	}
	client, err := oss.New(cfg.Endpoint, cfg.AccessKeyID, cfg.AccessKeySecret)
	if err != nil {
		return nil, fmt.Errorf("aliyunoss init client: %w", err)
	}
	bucket, err := client.Bucket(cfg.Bucket)
	if err != nil {
		return nil, fmt.Errorf("aliyunoss open bucket: %w", err)
	}
	return &Driver{
		cfg:    cfg,
		client: client,
		bucket: bucket,
	}, nil
}

func (d *Driver) Type() string { return "aliyun_oss" }

func (d *Driver) objectKey(key string) string {
	clean := strings.TrimLeft(key, "/")
	if d.cfg.Prefix == "" {
		return clean
	}
	return strings.TrimRight(d.cfg.Prefix, "/") + "/" + clean
}

func (d *Driver) Put(_ context.Context, key string, r io.Reader, size int64, meta driver.ObjectMeta) error {
	var opts []oss.Option
	if meta.ContentType != "" {
		opts = append(opts, oss.ContentType(meta.ContentType))
	}
	if size >= 0 {
		opts = append(opts, oss.ContentLength(size))
	}
	if meta.Tier != "" {
		if sc, ok := mapTierToOSS(meta.Tier); ok {
			opts = append(opts, oss.ObjectStorageClass(sc))
		}
	}
	return d.bucket.PutObject(d.objectKey(key), r, opts...)
}

func (d *Driver) Get(_ context.Context, key string, rangeOpt *driver.ByteRange) (io.ReadCloser, driver.ObjectMeta, error) {
	k := d.objectKey(key)
	var opts []oss.Option
	if rangeOpt != nil && rangeOpt.Length > 0 {
		opts = append(opts, oss.Range(rangeOpt.Offset, rangeOpt.Offset+rangeOpt.Length-1))
	} else if rangeOpt != nil && rangeOpt.Offset > 0 {
		opts = append(opts, oss.NormalizedRange(fmt.Sprintf("%d-", rangeOpt.Offset)))
	}

	rc, err := d.bucket.GetObject(k, opts...)
	if err != nil {
		if isOSSNotFound(err) {
			return nil, driver.ObjectMeta{}, driver.ErrNotFound
		}
		return nil, driver.ObjectMeta{}, err
	}
	meta, statErr := d.Stat(context.Background(), key)
	if statErr != nil {
		meta = driver.ObjectMeta{Key: key, Tier: driver.TierStandard}
	}
	return rc, meta, nil
}

func (d *Driver) Stat(_ context.Context, key string) (driver.ObjectMeta, error) {
	hdr, err := d.bucket.GetObjectDetailedMeta(d.objectKey(key))
	if err != nil {
		if isOSSNotFound(err) {
			return driver.ObjectMeta{}, driver.ErrNotFound
		}
		return driver.ObjectMeta{}, err
	}
	size, _ := strconv.ParseInt(hdr.Get("Content-Length"), 10, 64)
	tier := driver.StorageTier(strings.ToUpper(hdr.Get("X-Oss-Storage-Class")))
	if tier == "" {
		tier = driver.TierStandard
	}
	return driver.ObjectMeta{
		Key:         key,
		SizeBytes:   size,
		ContentType: hdr.Get("Content-Type"),
		ETag:        strings.Trim(hdr.Get("ETag"), `"`),
		Tier:        tier,
	}, nil
}

func (d *Driver) Delete(_ context.Context, key string) error {
	return d.bucket.DeleteObject(d.objectKey(key))
}

func (d *Driver) PresignPut(_ context.Context, key string, contentType string, ttl time.Duration) (string, error) {
	var opts []oss.Option
	if contentType != "" {
		opts = append(opts, oss.ContentType(contentType))
	}
	return d.bucket.SignURL(d.objectKey(key), oss.HTTPPut, int64(ttl.Seconds()), opts...)
}

func (d *Driver) PresignGet(_ context.Context, key string, ttl time.Duration) (string, error) {
	return d.bucket.SignURL(d.objectKey(key), oss.HTTPGet, int64(ttl.Seconds()))
}

func (d *Driver) ProbeHealth(_ context.Context) (driver.NodeMetrics, error) {
	start := time.Now()
	_, err := d.bucket.ListObjects(oss.MaxKeys(1))
	if err != nil {
		return driver.NodeMetrics{Healthy: false}, err
	}
	return driver.NodeMetrics{
		Healthy:   true,
		LatencyMs: time.Since(start).Milliseconds(),
	}, nil
}

func (d *Driver) ChangeStorageClass(_ context.Context, key string, targetClass driver.StorageTier) error {
	sc, ok := mapTierToOSS(targetClass)
	if !ok {
		return fmt.Errorf("unsupported oss storage class: %s", targetClass)
	}
	k := d.objectKey(key)
	_, err := d.bucket.CopyObject(k, k, oss.ObjectStorageClass(sc))
	return err
}

func (d *Driver) RestoreObject(_ context.Context, key string, _ int, _ driver.RestoreSpeed) error {
	return d.bucket.RestoreObject(d.objectKey(key))
}

func (d *Driver) GetRestoreStatus(_ context.Context, key string) (driver.RestoreInfo, error) {
	hdr, err := d.bucket.GetObjectMeta(d.objectKey(key))
	if err != nil {
		if isOSSNotFound(err) {
			return driver.RestoreInfo{}, driver.ErrNotFound
		}
		return driver.RestoreInfo{}, err
	}
	restoreHdr := hdr.Get("X-Oss-Restore")
	if restoreHdr == "" {
		return driver.RestoreInfo{Status: driver.RestoreNone}, nil
	}
	if strings.Contains(restoreHdr, `ongoing-request="true"`) {
		return driver.RestoreInfo{Status: driver.RestoreRestoring}, nil
	}
	return driver.RestoreInfo{Status: driver.RestoreRestored}, nil
}

func mapTierToOSS(tier driver.StorageTier) (oss.StorageClassType, bool) {
	switch tier {
	case driver.TierStandard, driver.TierHotSSD:
		return oss.StorageStandard, true
	case driver.TierIA:
		return oss.StorageIA, true
	case driver.TierArchive:
		return oss.StorageArchive, true
	case driver.TierColdArchive:
		return oss.StorageColdArchive, true
	default:
		return "", false
	}
}

func isOSSNotFound(err error) bool {
	var srvErr oss.ServiceError
	if errors.As(err, &srvErr) {
		return srvErr.StatusCode == http.StatusNotFound || srvErr.Code == "NoSuchKey"
	}
	return false
}

// BucketObject describes a file inside an OSS bucket for console browsing.
type BucketObject struct {
	Key          string    `json:"key"`
	SizeBytes    int64     `json:"size_bytes"`
	LastModified time.Time `json:"last_modified"`
	StorageClass string    `json:"storage_class"`
	ETag         string    `json:"etag"`
}

// ListObjects lists objects under prefix in the OSS bucket.
func (d *Driver) ListObjects(prefix string, maxKeys int) ([]BucketObject, error) {
	if maxKeys <= 0 {
		maxKeys = 100
	}
	var opts []oss.Option
	p := d.objectKey(prefix)
	if p != "" {
		opts = append(opts, oss.Prefix(p))
	}
	opts = append(opts, oss.MaxKeys(maxKeys))
	res, err := d.bucket.ListObjects(opts...)
	if err != nil {
		return nil, err
	}
	out := make([]BucketObject, 0, len(res.Objects))
	for _, o := range res.Objects {
		out = append(out, BucketObject{
			Key:          o.Key,
			SizeBytes:    o.Size,
			LastModified: o.LastModified,
			StorageClass: o.StorageClass,
			ETag:         strings.Trim(o.ETag, `"`),
		})
	}
	return out, nil
}

// ApplyACL updates the bucket ACL on Aliyun OSS.
func (d *Driver) ApplyACL(acl string) error {
	switch acl {
	case "private", "public-read", "public-read-write":
		return d.client.SetBucketACL(d.cfg.Bucket, oss.ACLType(acl))
	default:
		return fmt.Errorf("invalid OSS ACL: %s", acl)
	}
}

// ApplyReferer updates hotlink protection (Referer whitelist) on Aliyun OSS.
func (d *Driver) ApplyReferer(allowEmpty bool, referers []string) error {
	return d.client.SetBucketReferer(d.cfg.Bucket, referers, allowEmpty)
}

// ApplyCORS updates CORS rules on Aliyun OSS.
func (d *Driver) ApplyCORS(origins, methods, headers []string, maxAge int) error {
	if len(origins) == 0 || len(methods) == 0 {
		return d.client.DeleteBucketCORS(d.cfg.Bucket)
	}
	rule := oss.CORSRule{
		AllowedOrigin: origins,
		AllowedMethod: methods,
		AllowedHeader: headers,
		MaxAgeSeconds: maxAge,
	}
	return d.client.SetBucketCORS(d.cfg.Bucket, []oss.CORSRule{rule})
}
