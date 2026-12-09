package main

import (
	"context"
	"crypto/rand"
	"database/sql"
	"encoding/hex"
	"log"
	"net/http"
	"os"
	"strconv"
	"time"

	"github.com/liyuliang/meshimage/server/internal/app/album"
	"github.com/liyuliang/meshimage/server/internal/control/config"
	"github.com/liyuliang/meshimage/server/internal/control/migrator"
	"github.com/liyuliang/meshimage/server/internal/control/node"
	"github.com/liyuliang/meshimage/server/internal/control/scheduler"
	"github.com/liyuliang/meshimage/server/internal/driver"
	"github.com/liyuliang/meshimage/server/internal/driver/aliyunoss"
	"github.com/liyuliang/meshimage/server/internal/driver/localcache"
	"github.com/liyuliang/meshimage/server/internal/gateway/native"
	"github.com/liyuliang/meshimage/server/internal/store/pg"
)

func main() {
	addr := os.Getenv("MESHIMAGE_ADDR")
	if addr == "" {
		addr = ":8080"
	}

	minFreeBytes := int64(64 * 1024 * 1024)
	if raw := os.Getenv("MESHIMAGE_MIN_FREE_BYTES"); raw != "" {
		if parsed, err := strconv.ParseInt(raw, 10, 64); err == nil && parsed >= 0 {
			minFreeBytes = parsed
		}
	}

	yamlCfg, _ := config.LoadYAMLConfig(envOr("MESHIMAGE_CONFIG", "../config.yaml"))

	if addr == ":8080" && yamlCfg.Server.AdminAddr != "" {
		addr = yamlCfg.Server.AdminAddr
	}
	myphotoAddr := envOr("MESHIMAGE_MYPHOTO_ADDR", envOrVal(yamlCfg.Server.MyPhotoAddr, ":8081"))

	dsn := os.Getenv("MESHIMAGE_DSN")
	if dsn == "" {
		dsn = yamlCfg.Postgres.DSN
	}

	var (
		db      *sql.DB
		nodes   *node.Manager
		invites *node.InviteManager
		svc     *migrator.Service
		appSvc  *album.Service
		err     error
	)

	if dsn != "" {
		schema := envOr("MESHIMAGE_DB_SCHEMA", envOrVal(yamlCfg.Postgres.Schema, "meshimage"))
		ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		db, err = pg.Open(ctx, dsn, schema)
		cancel()
		if err != nil {
			log.Fatalf("connect postgresql (schema=%s): %v", schema, err)
		}
		defer db.Close()
		log.Printf("connected to postgresql using schema=%s", schema)

		nodes, err = node.NewManagerWithDB(db)
		if err != nil {
			log.Fatalf("load nodes: %v", err)
		}
		invites, err = node.NewInviteManagerWithDB(db)
		if err != nil {
			log.Fatalf("load invites: %v", err)
		}
		svc, err = migrator.NewServiceWithDB(nodes, scheduler.Config{
			DefaultMaxUsagePct: 85,
			MinFreeBytes:       minFreeBytes,
		}, db)
		if err != nil {
			log.Fatalf("load objects: %v", err)
		}
		appSvc, err = album.NewServiceWithDB(db)
		if err != nil {
			log.Fatalf("load album data: %v", err)
		}
	} else {
		log.Println("MESHIMAGE_DSN not set, running in memory-only mode")
		nodes = node.NewManager()
		invites = node.NewInviteManager()
		svc = migrator.NewService(nodes, scheduler.Config{
			DefaultMaxUsagePct: 85,
			MinFreeBytes:       minFreeBytes,
		})
		appSvc = album.NewService()
	}

	cfgMgr := config.NewManager(os.Getenv("MESHIMAGE_MASTER_KEY"), db)

	if appSvc.UserCount() == 0 {
		adminPass := os.Getenv("MESHIMAGE_ADMIN_PASSWORD")
		if adminPass == "" {
			buf := make([]byte, 6)
			_, _ = rand.Read(buf)
			adminPass = "Mesh@" + hex.EncodeToString(buf)
		}
		if created, u, err := appSvc.EnsureInitialAdmin("admin", adminPass, album.DefaultAdminQuotaBytes); err == nil && created {
			if db != nil {
				cfgMgr.SetConfig("auth.initial_admin_id", strconv.FormatInt(u.ID, 10), "string", "Initial admin user ID stored in PostgreSQL users table")
				log.Printf("[INIT] created initial admin account in PostgreSQL (users.password_hash): username=%s password=%s (id=%d)", u.Username, adminPass, u.ID)
			} else {
				log.Printf("[INIT] created initial admin account (in-memory, set MESHIMAGE_DSN to persist in PostgreSQL): username=%s password=%s (id=%d)", u.Username, adminPass, u.ID)
			}
		}
	}
	if ep := envOr("MESHIMAGE_LOGTO_ENDPOINT", yamlCfg.Logto.Endpoint); ep != "" {
		cfgMgr.SetConfig("logto.endpoint", ep, "string", "Logto OIDC endpoint")
		cfgMgr.SetConfig("logto.app_id", envOr("MESHIMAGE_LOGTO_APP_ID", yamlCfg.Logto.AppID), "string", "Logto App ID")
		cfgMgr.SetConfig("logto.app_secret", envOr("MESHIMAGE_LOGTO_APP_SECRET", yamlCfg.Logto.AppSecret), "string", "Logto App Secret")
		cfgMgr.SetConfig("logto.resource", envOr("MESHIMAGE_LOGTO_RESOURCE", yamlCfg.Logto.Resource), "string", "Logto API Resource")
		log.Printf("configured Logto OIDC endpoint: %s", ep)
	}
	cloudDrivers := make(map[string]driver.StorageDriver)

	// Optional auto-registration of Aliyun OSS cloud storage node from config.yaml.
	if yamlCfg.OSS.Key != "" && yamlCfg.OSS.Secret != "" && yamlCfg.OSS.Endpoint != "" && yamlCfg.OSS.Bucket != "" {
		region := envOrVal(yamlCfg.OSS.Region, "cn-guangzhou")
		if _, err := cfgMgr.SaveCredential("default-aliyun-oss", "ALIYUN_OSS", yamlCfg.OSS.Endpoint, region, yamlCfg.OSS.Bucket, yamlCfg.OSS.Key, yamlCfg.OSS.Secret); err != nil {
			log.Printf("warn: save oss credential failed: %v", err)
		}
		if ossDrv, err := aliyunoss.New(aliyunoss.Config{
			Endpoint:        yamlCfg.OSS.Endpoint,
			Region:          region,
			Bucket:          yamlCfg.OSS.Bucket,
			AccessKeyID:     yamlCfg.OSS.Key,
			AccessKeySecret: yamlCfg.OSS.Secret,
			Prefix:          yamlCfg.OSS.Prefix,
		}); err == nil {
			ossNodeID := "oss-" + yamlCfg.OSS.Bucket
			nodes.Register(node.Node{
				ID:         ossNodeID,
				Name:       "Aliyun OSS (" + yamlCfg.OSS.Bucket + ")",
				RoleMode:   node.RoleStorageOnly,
				DriverType: "ALIYUN_OSS",
				Region:     region,
				Endpoint:   "https://" + yamlCfg.OSS.Bucket + "." + yamlCfg.OSS.Endpoint,
				DiskType:   node.DiskCloudObject,
				TotalBytes: 1024 * 1024 * 1024 * 1024, // 1TB logical quota
				FreeBytes:  1024 * 1024 * 1024 * 1024,
				MaxBWMbps:  1000,
			})
			svc.RegisterDriver(ossNodeID, ossDrv)
			cloudDrivers[ossNodeID] = ossDrv
			if yamlCfg.OSS.DirectTransfer {
				cfgMgr.SetConfig("external_storage.direct_transfer."+ossNodeID, "true", "bool", "Client direct upload/download toggle")
			}
			log.Printf("registered cloud storage node %s (%s, direct_transfer=%v)", ossNodeID, yamlCfg.OSS.Endpoint, yamlCfg.OSS.DirectTransfer)
		}
	}
	if nRestored := native.RestorePersistedCloudStorages(cfgMgr, nodes, svc); nRestored > 0 {
		log.Printf("[INIT] restored %d external cloud storage node(s) from PostgreSQL", nRestored)
	}

	// Always register a built-in 1GB local storage node on the control plane by default (unless explicitly disabled).
	if os.Getenv("MESHIMAGE_DISABLE_DEFAULT_LOCAL_NODE") != "true" {
		const fallbackQuotaBytes int64 = 1 * 1024 * 1024 * 1024
		localDir := envOr("MESHIMAGE_LOCAL_STORAGE_DIR", "./data/local-storage-1gb")
		if localDrv, err := localcache.New(localDir, fallbackQuotaBytes); err != nil {
			log.Printf("warn: init default 1GB local storage node failed: %v", err)
		} else {
			const fallbackID = "default-local-1gb"
			var usedBytes int64
			if h, hErr := localDrv.ProbeHealth(context.Background()); hErr == nil {
				usedBytes = h.UsedBytes
			}
			freeBytes := fallbackQuotaBytes - usedBytes
			if freeBytes < 0 {
				freeBytes = 0
			}
			nodes.Register(node.Node{
				ID:         fallbackID,
				Name:       "Default Local Storage (1GB)",
				RoleMode:   node.RoleStorageOnly,
				DriverType: "LOCAL_FALLBACK",
				Region:     envOr("MESHIMAGE_DEFAULT_REGION", "local-default"),
				Endpoint:   "local://" + localDir,
				DiskType:   node.DiskSSD,
				TotalBytes: fallbackQuotaBytes,
				UsedBytes:  usedBytes,
				FreeBytes:  freeBytes,
				MaxBWMbps:  500,
			})
			svc.RegisterDriver(fallbackID, localDrv)
			cloudDrivers[fallbackID] = localDrv
			log.Printf("[INIT] registered default 1GB local storage node (%s, dir=%s, used=%d)", fallbackID, localDir, usedBytes)
		}
	}

	routerOpts := native.RouterOptions{
		Nodes:       nodes,
		Migrator:    svc,
		Invites:     invites,
		App:         appSvc,
		Config:      cfgMgr,
		RequireAuth: true,
	}
	srv := &http.Server{
		Addr:              addr,
		Handler:           native.NewRouterWithOptions(routerOpts),
		ReadHeaderTimeout: 10 * time.Second,
	}
	myphotoSrv := &http.Server{
		Addr:              myphotoAddr,
		Handler:           native.NewMyPhotoRouter(routerOpts),
		ReadHeaderTimeout: 10 * time.Second,
	}

	// Background health-check & replica auto-heal / trim loop.
	go func() {
		ticker := time.NewTicker(10 * time.Second)
		defer ticker.Stop()
		for range ticker.C {
			for cid, drv := range cloudDrivers {
				ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
				h, hErr := drv.ProbeHealth(ctx)
				cancel()
				if hErr == nil && h.Healthy {
					if n, err := nodes.Get(cid); err == nil {
						_, _ = nodes.Heartbeat(cid, node.HeartbeatPayload{
							UsedBytes:     n.UsedBytes,
							FreeBytes:     n.FreeBytes,
							CurrentBWMbps: n.MaxBWMbps,
						})
					}
				}
			}
			if stale := nodes.MarkStaleOffline(45 * time.Second); len(stale) > 0 {
				log.Printf("marked stale nodes offline: %v", stale)
			}
			if res, err := svc.ReconcileReplicas(context.Background()); err == nil && (res.HealedReplicas > 0 || res.TrimmedReplicas > 0) {
				log.Printf("reconciled replicas: healed=%d trimmed=%d checked=%d", res.HealedReplicas, res.TrimmedReplicas, res.CheckedObjects)
			}
		}
	}()

	// Background lifecycle archive sweep & expired trash purge loop.
	go func() {
		ticker := time.NewTicker(1 * time.Hour)
		defer ticker.Stop()
		for range ticker.C {
			now := time.Now().UTC()
			if archived := appSvc.RunArchiveSweep(now); len(archived) > 0 {
				log.Printf("lifecycle sweep archived %d assets", len(archived))
			}
			if purged := appSvc.PurgeExpiredAssets(now); len(purged) > 0 {
				log.Printf("trash purge removed %d expired assets", len(purged))
			}
		}
	}()

	go func() {
		log.Printf("MyPhoto user web listening on %s", myphotoAddr)
		if err := myphotoSrv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatalf("myphoto server error: %v", err)
		}
	}()

	log.Printf("meshimage-admin control-plane listening on %s", addr)
	if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Fatalf("server error: %v", err)
	}
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func envOrVal(v, fallback string) string {
	if v != "" {
		return v
	}
	return fallback
}
