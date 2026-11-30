package ossadapter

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

func TestOSSAdapter_PutHeadGetListAndDelete(t *testing.T) {
	drv, err := localcache.New(t.TempDir(), 10*1024*1024)
	if err != nil {
		t.Fatalf("localcache: %v", err)
	}
	ag := httptest.NewServer(agent.NewServer(drv))
	defer ag.Close()

	mgr := node.NewManager()
	mgr.Register(node.Node{
		ID: "oss-node-1", RoleMode: node.RoleStorageOnly, Region: "cn-guangzhou", Endpoint: ag.URL,
		DiskType: node.DiskSSD, TotalBytes: 100000, FreeBytes: 100000, MaxBWMbps: 500,
	})
	svc := migrator.NewService(mgr, scheduler.Config{DefaultMaxUsagePct: 85, MinFreeBytes: 0})

	ossSrv := httptest.NewServer(NewHandler(svc, 1))
	defer ossSrv.Close()
	c := ossSrv.Client()

	payload := []byte("oss-compatible-photo-bytes")
	putReq, _ := http.NewRequest(http.MethodPut, ossSrv.URL+"/meshimage/albums/p1.heic", bytes.NewReader(payload))
	putReq.Header.Set("Content-Type", "image/heic")
	putResp, err := c.Do(putReq)
	if err != nil || putResp.StatusCode != http.StatusOK || putResp.Header.Get("x-oss-hash-sha256") == "" {
		t.Fatalf("OSS Put failed: err=%v resp=%v", err, putResp)
	}
	_ = putResp.Body.Close()

	getResp, err := c.Get(ossSrv.URL + "/meshimage/albums/p1.heic")
	if err != nil || getResp.StatusCode != http.StatusOK {
		t.Fatalf("OSS Get failed: err=%v resp=%v", err, getResp)
	}
	got, _ := io.ReadAll(getResp.Body)
	_ = getResp.Body.Close()
	if !bytes.Equal(got, payload) {
		t.Fatalf("OSS Get payload mismatch")
	}

	listResp, err := c.Get(ossSrv.URL + "/meshimage?prefix=albums/")
	if err != nil || listResp.StatusCode != http.StatusOK {
		t.Fatalf("OSS ListObjects failed: err=%v resp=%v", err, listResp)
	}
	var listRes ListBucketResult
	if err := xml.NewDecoder(listResp.Body).Decode(&listRes); err != nil {
		t.Fatalf("decode XML: %v", err)
	}
	_ = listResp.Body.Close()
	if len(listRes.Contents) != 1 || listRes.Contents[0].Key != "albums/p1.heic" {
		t.Fatalf("unexpected ListObjects result: %+v", listRes)
	}

	delReq, _ := http.NewRequest(http.MethodDelete, ossSrv.URL+"/meshimage/albums/p1.heic", nil)
	delResp, err := c.Do(delReq)
	if err != nil || delResp.StatusCode != http.StatusNoContent {
		t.Fatalf("OSS Delete failed: err=%v resp=%v", err, delResp)
	}
	_ = delResp.Body.Close()
}
