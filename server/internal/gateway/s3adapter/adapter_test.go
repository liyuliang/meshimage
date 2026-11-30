package s3adapter

import (
	"bytes"
	"encoding/xml"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/liyuliang/meshimage/server/agent"
	"github.com/liyuliang/meshimage/server/internal/control/migrator"
	"github.com/liyuliang/meshimage/server/internal/control/node"
	"github.com/liyuliang/meshimage/server/internal/control/scheduler"
	"github.com/liyuliang/meshimage/server/internal/driver/localcache"
)

func TestS3Adapter_PutHeadGetListAndDelete(t *testing.T) {
	drv, err := localcache.New(t.TempDir(), 10*1024*1024)
	if err != nil {
		t.Fatalf("localcache: %v", err)
	}
	ag := httptest.NewServer(agent.NewServer(drv))
	defer ag.Close()

	mgr := node.NewManager()
	mgr.Register(node.Node{
		ID: "s3-node-1", RoleMode: node.RoleStorageOnly, Region: "cn-east", Endpoint: ag.URL,
		DiskType: node.DiskSSD, TotalBytes: 100000, FreeBytes: 100000, MaxBWMbps: 500,
	})
	svc := migrator.NewService(mgr, scheduler.Config{DefaultMaxUsagePct: 85, MinFreeBytes: 0})

	s3Srv := httptest.NewServer(NewHandler(svc, 1))
	defer s3Srv.Close()
	c := s3Srv.Client()

	payload := []byte("s3-compatible-photo-bytes")
	putReq, _ := http.NewRequest(http.MethodPut, s3Srv.URL+"/photos/2026/img1.jpg", bytes.NewReader(payload))
	putReq.Header.Set("Content-Type", "image/jpeg")
	putResp, err := c.Do(putReq)
	if err != nil || putResp.StatusCode != http.StatusOK {
		t.Fatalf("S3 PutObject failed: err=%v resp=%v", err, putResp)
	}
	_ = putResp.Body.Close()

	headReq, _ := http.NewRequest(http.MethodHead, s3Srv.URL+"/photos/2026/img1.jpg", nil)
	headResp, err := c.Do(headReq)
	if err != nil || headResp.StatusCode != http.StatusOK || headResp.Header.Get("ETag") == "" {
		t.Fatalf("S3 HeadObject failed: err=%v resp=%v", err, headResp)
	}
	_ = headResp.Body.Close()

	getResp, err := c.Get(s3Srv.URL + "/photos/2026/img1.jpg")
	if err != nil || getResp.StatusCode != http.StatusOK {
		t.Fatalf("S3 GetObject failed: err=%v resp=%v", err, getResp)
	}
	got, _ := io.ReadAll(getResp.Body)
	_ = getResp.Body.Close()
	if !bytes.Equal(got, payload) {
		t.Fatalf("S3 GetObject payload mismatch")
	}

	listResp, err := c.Get(s3Srv.URL + "/photos?list-type=2&prefix=2026/")
	if err != nil || listResp.StatusCode != http.StatusOK {
		t.Fatalf("S3 ListObjectsV2 failed: err=%v resp=%v", err, listResp)
	}
	var listRes ListBucketResult
	if err := xml.NewDecoder(listResp.Body).Decode(&listRes); err != nil {
		t.Fatalf("decode XML: %v", err)
	}
	_ = listResp.Body.Close()
	if listRes.KeyCount != 1 || listRes.Contents[0].Key != "2026/img1.jpg" {
		t.Fatalf("unexpected ListObjectsV2 result: %+v", listRes)
	}

	delReq, _ := http.NewRequest(http.MethodDelete, s3Srv.URL+"/photos/2026/img1.jpg", nil)
	delResp, err := c.Do(delReq)
	if err != nil || delResp.StatusCode != http.StatusNoContent {
		t.Fatalf("S3 DeleteObject failed: err=%v resp=%v", err, delResp)
	}
	_ = delResp.Body.Close()
}
