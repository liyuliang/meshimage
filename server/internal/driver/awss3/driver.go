package awss3

import (
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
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

// Driver implements driver.StorageDriver for S3-compatible object stores using AWS SigV4.
type Driver struct {
	cfg    Config
	client *http.Client
}

// New creates an S3-compatible driver instance.
func New(cfg Config) *Driver {
	if cfg.Region == "" {
		cfg.Region = "us-east-1"
	}
	return &Driver{
		cfg:    cfg,
		client: &http.Client{Timeout: 60 * time.Second},
	}
}

func (d *Driver) Type() string { return "aws_s3" }

func (d *Driver) objectURL(key string) string {
	ep := strings.TrimRight(d.cfg.Endpoint, "/")
	if !strings.HasPrefix(ep, "http://") && !strings.HasPrefix(ep, "https://") {
		ep = "https://" + ep
	}
	clean := strings.TrimLeft(key, "/")
	if d.cfg.UsePathStyle || strings.Contains(ep, "127.0.0.1") || strings.Contains(ep, "localhost") {
		if clean == "" {
			return ep + "/" + d.cfg.Bucket
		}
		return ep + "/" + d.cfg.Bucket + "/" + clean
	}
	u, err := url.Parse(ep)
	if err != nil {
		return ep + "/" + d.cfg.Bucket + "/" + clean
	}
	u.Host = d.cfg.Bucket + "." + u.Host
	if clean != "" {
		u.Path = "/" + clean
	}
	return u.String()
}

func (d *Driver) signRequest(req *http.Request, payloadHash string) {
	now := time.Now().UTC()
	amzDate := now.Format("20060102T150405Z")
	dateStamp := now.Format("20060102")

	req.Header.Set("x-amz-date", amzDate)
	req.Header.Set("x-amz-content-sha256", payloadHash)
	if req.Host == "" {
		req.Host = req.URL.Host
	}

	canonicalHeaders := fmt.Sprintf("host:%s\nx-amz-content-sha256:%s\nx-amz-date:%s\n", req.Host, payloadHash, amzDate)
	signedHeaders := "host;x-amz-content-sha256;x-amz-date"
	canonicalURI := req.URL.EscapedPath()
	if canonicalURI == "" {
		canonicalURI = "/"
	}
	canonicalQuery := req.URL.RawQuery
	canonicalReq := strings.Join([]string{
		req.Method,
		canonicalURI,
		canonicalQuery,
		canonicalHeaders,
		signedHeaders,
		payloadHash,
	}, "\n")

	scope := dateStamp + "/" + d.cfg.Region + "/s3/aws4_request"
	crSum := sha256.Sum256([]byte(canonicalReq))
	stringToSign := "AWS4-HMAC-SHA256\n" + amzDate + "\n" + scope + "\n" + hex.EncodeToString(crSum[:])

	signingKey := getSignatureKey(d.cfg.SecretAccessKey, dateStamp, d.cfg.Region, "s3")
	sig := hex.EncodeToString(hmacSHA256(signingKey, stringToSign))
	req.Header.Set("Authorization", fmt.Sprintf("AWS4-HMAC-SHA256 Credential=%s/%s, SignedHeaders=%s, Signature=%s",
		d.cfg.AccessKeyID, scope, signedHeaders, sig))
}

func hmacSHA256(key []byte, data string) []byte {
	mac := hmac.New(sha256.New, key)
	_, _ = mac.Write([]byte(data))
	return mac.Sum(nil)
}

func getSignatureKey(secret, dateStamp, region, service string) []byte {
	kDate := hmacSHA256([]byte("AWS4"+secret), dateStamp)
	kRegion := hmacSHA256(kDate, region)
	kService := hmacSHA256(kRegion, service)
	return hmacSHA256(kService, "aws4_request")
}

func (d *Driver) Put(ctx context.Context, key string, r io.Reader, size int64, meta driver.ObjectMeta) error {
	data, err := io.ReadAll(r)
	if err != nil {
		return err
	}
	sum := sha256.Sum256(data)
	payloadHash := hex.EncodeToString(sum[:])

	req, err := http.NewRequestWithContext(ctx, http.MethodPut, d.objectURL(key), bytes.NewReader(data))
	if err != nil {
		return err
	}
	req.ContentLength = int64(len(data))
	if meta.ContentType != "" {
		req.Header.Set("Content-Type", meta.ContentType)
	}
	if meta.Tier != "" {
		req.Header.Set("x-amz-storage-class", mapTierToS3(meta.Tier))
	}
	d.signRequest(req, payloadHash)

	resp, err := d.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return fmt.Errorf("s3 put failed (%d): %s", resp.StatusCode, strings.TrimSpace(string(msg)))
	}
	return nil
}

func (d *Driver) Get(ctx context.Context, key string, rangeOpt *driver.ByteRange) (io.ReadCloser, driver.ObjectMeta, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, d.objectURL(key), nil)
	if err != nil {
		return nil, driver.ObjectMeta{}, err
	}
	if rangeOpt != nil && rangeOpt.Length > 0 {
		req.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", rangeOpt.Offset, rangeOpt.Offset+rangeOpt.Length-1))
	} else if rangeOpt != nil && rangeOpt.Offset > 0 {
		req.Header.Set("Range", fmt.Sprintf("bytes=%d-", rangeOpt.Offset))
	}
	d.signRequest(req, "UNSIGNED-PAYLOAD")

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
		return nil, driver.ObjectMeta{}, fmt.Errorf("s3 get failed (%d)", resp.StatusCode)
	}
	size, _ := strconv.ParseInt(resp.Header.Get("Content-Length"), 10, 64)
	return resp.Body, driver.ObjectMeta{
		Key:         key,
		SizeBytes:   size,
		ContentType: resp.Header.Get("Content-Type"),
		ETag:        strings.Trim(resp.Header.Get("ETag"), `"`),
		Tier:        driver.TierStandard,
	}, nil
}

func (d *Driver) Stat(ctx context.Context, key string) (driver.ObjectMeta, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodHead, d.objectURL(key), nil)
	if err != nil {
		return driver.ObjectMeta{}, err
	}
	d.signRequest(req, "UNSIGNED-PAYLOAD")

	resp, err := d.client.Do(req)
	if err != nil {
		return driver.ObjectMeta{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		return driver.ObjectMeta{}, driver.ErrNotFound
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return driver.ObjectMeta{}, fmt.Errorf("s3 head failed (%d)", resp.StatusCode)
	}
	size, _ := strconv.ParseInt(resp.Header.Get("Content-Length"), 10, 64)
	return driver.ObjectMeta{
		Key:         key,
		SizeBytes:   size,
		ContentType: resp.Header.Get("Content-Type"),
		ETag:        strings.Trim(resp.Header.Get("ETag"), `"`),
		Tier:        driver.TierStandard,
	}, nil
}

func (d *Driver) Delete(ctx context.Context, key string) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodDelete, d.objectURL(key), nil)
	if err != nil {
		return err
	}
	d.signRequest(req, "UNSIGNED-PAYLOAD")

	resp, err := d.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent && resp.StatusCode != http.StatusOK {
		return fmt.Errorf("s3 delete failed (%d)", resp.StatusCode)
	}
	return nil
}

func (d *Driver) presign(method, key string, ttl time.Duration) (string, error) {
	u, err := url.Parse(d.objectURL(key))
	if err != nil {
		return "", err
	}
	now := time.Now().UTC()
	amzDate := now.Format("20060102T150405Z")
	dateStamp := now.Format("20060102")
	scope := dateStamp + "/" + d.cfg.Region + "/s3/aws4_request"

	q := u.Query()
	q.Set("X-Amz-Algorithm", "AWS4-HMAC-SHA256")
	q.Set("X-Amz-Credential", d.cfg.AccessKeyID+"/"+scope)
	q.Set("X-Amz-Date", amzDate)
	q.Set("X-Amz-Expires", strconv.Itoa(int(ttl.Seconds())))
	q.Set("X-Amz-SignedHeaders", "host")
	u.RawQuery = q.Encode()

	canonicalReq := strings.Join([]string{
		method,
		u.EscapedPath(),
		u.RawQuery,
		"host:" + u.Host + "\n",
		"host",
		"UNSIGNED-PAYLOAD",
	}, "\n")
	crSum := sha256.Sum256([]byte(canonicalReq))
	stringToSign := "AWS4-HMAC-SHA256\n" + amzDate + "\n" + scope + "\n" + hex.EncodeToString(crSum[:])
	sig := hex.EncodeToString(hmacSHA256(getSignatureKey(d.cfg.SecretAccessKey, dateStamp, d.cfg.Region, "s3"), stringToSign))
	u.RawQuery = u.RawQuery + "&X-Amz-Signature=" + sig
	return u.String(), nil
}

func (d *Driver) PresignPut(_ context.Context, key string, _ string, ttl time.Duration) (string, error) {
	return d.presign(http.MethodPut, key, ttl)
}

func (d *Driver) PresignGet(_ context.Context, key string, ttl time.Duration) (string, error) {
	return d.presign(http.MethodGet, key, ttl)
}

func (d *Driver) ProbeHealth(ctx context.Context) (driver.NodeMetrics, error) {
	start := time.Now()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, d.objectURL("")+"?list-type=2&max-keys=1", nil)
	if err != nil {
		return driver.NodeMetrics{Healthy: false}, err
	}
	d.signRequest(req, "UNSIGNED-PAYLOAD")

	resp, err := d.client.Do(req)
	if err != nil {
		return driver.NodeMetrics{Healthy: false}, err
	}
	_ = resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return driver.NodeMetrics{Healthy: false}, fmt.Errorf("s3 probe status %d", resp.StatusCode)
	}
	return driver.NodeMetrics{
		Healthy:   true,
		LatencyMs: time.Since(start).Milliseconds(),
	}, nil
}

func (d *Driver) ChangeStorageClass(ctx context.Context, key string, targetClass driver.StorageTier) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodPut, d.objectURL(key), nil)
	if err != nil {
		return err
	}
	req.Header.Set("x-amz-copy-source", "/"+d.cfg.Bucket+"/"+strings.TrimLeft(key, "/"))
	req.Header.Set("x-amz-storage-class", mapTierToS3(targetClass))
	req.Header.Set("x-amz-metadata-directive", "COPY")
	d.signRequest(req, "UNSIGNED-PAYLOAD")

	resp, err := d.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("s3 change storage class failed (%d)", resp.StatusCode)
	}
	return nil
}

func (d *Driver) RestoreObject(ctx context.Context, key string, days int, speed driver.RestoreSpeed) error {
	if days <= 0 {
		days = 3
	}
	if speed == "" {
		speed = driver.RestoreSpeedStandard
	}
	body := fmt.Sprintf(`<RestoreRequest xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Days>%d</Days><GlacierJobParameters><Tier>%s</Tier></GlacierJobParameters></RestoreRequest>`, days, speed)
	sum := sha256.Sum256([]byte(body))

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, d.objectURL(key)+"?restore", strings.NewReader(body))
	if err != nil {
		return err
	}
	d.signRequest(req, hex.EncodeToString(sum[:]))

	resp, err := d.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusAccepted && resp.StatusCode != http.StatusOK {
		return fmt.Errorf("s3 restore failed (%d)", resp.StatusCode)
	}
	return nil
}

func (d *Driver) GetRestoreStatus(ctx context.Context, key string) (driver.RestoreInfo, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodHead, d.objectURL(key), nil)
	if err != nil {
		return driver.RestoreInfo{}, err
	}
	d.signRequest(req, "UNSIGNED-PAYLOAD")

	resp, err := d.client.Do(req)
	if err != nil {
		return driver.RestoreInfo{}, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		return driver.RestoreInfo{}, driver.ErrNotFound
	}
	hdr := resp.Header.Get("x-amz-restore")
	if hdr == "" {
		return driver.RestoreInfo{Status: driver.RestoreNone}, nil
	}
	if strings.Contains(hdr, `ongoing-request="true"`) {
		return driver.RestoreInfo{Status: driver.RestoreRestoring}, nil
	}
	return driver.RestoreInfo{Status: driver.RestoreRestored}, nil
}

func mapTierToS3(tier driver.StorageTier) string {
	switch tier {
	case driver.TierIA:
		return "STANDARD_IA"
	case driver.TierArchive:
		return "GLACIER_IR"
	case driver.TierColdArchive:
		return "GLACIER"
	case driver.TierDeepArchive:
		return "DEEP_ARCHIVE"
	default:
		return "STANDARD"
	}
}
