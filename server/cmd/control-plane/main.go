package main

import (
	"context"
	"log"
	"net/http"
	"os"
	"strconv"
	"time"

	"github.com/liyuliang/meshimage/server/internal/control/migrator"
	"github.com/liyuliang/meshimage/server/internal/control/node"
	"github.com/liyuliang/meshimage/server/internal/control/scheduler"
	"github.com/liyuliang/meshimage/server/internal/gateway/native"
	"github.com/liyuliang/meshimage/server/internal/store/pg"
)

func main() {
	addr := os.Getenv("MESHIMAGE_ADDR")
	if addr == "" {
		addr = ":8080"
	}

	minFreeBytes := int64(64 * 1024 * 1024) // 64MB hard floor; 85% max usage cap already reserves 15% per node
	if raw := os.Getenv("MESHIMAGE_MIN_FREE_BYTES"); raw != "" {
		if parsed, err := strconv.ParseInt(raw, 10, 64); err == nil && parsed >= 0 {
			minFreeBytes = parsed
		}
	}

	var (
		nodes   *node.Manager
		invites *node.InviteManager
		svc     *migrator.Service
		err     error
	)

	if dsn := os.Getenv("MESHIMAGE_DSN"); dsn != "" {
		schema := os.Getenv("MESHIMAGE_DB_SCHEMA")
		if schema == "" {
			schema = "meshimage"
		}
		ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		db, dbErr := pg.Open(ctx, dsn, schema)
		cancel()
		if dbErr != nil {
			log.Fatalf("connect postgresql (schema=%s): %v", schema, dbErr)
		}
		defer db.Close()
		log.Printf("connected to postgresql using schema=%s", schema)

		nodes, err = node.NewManagerWithDB(db)
		if err != nil {
			log.Fatalf("load nodes from db: %v", err)
		}
		invites, err = node.NewInviteManagerWithDB(db)
		if err != nil {
			log.Fatalf("load invites from db: %v", err)
		}
		svc, err = migrator.NewServiceWithDB(nodes, scheduler.Config{
			DefaultMaxUsagePct: 85,
			MinFreeBytes:       minFreeBytes,
		}, db)
		if err != nil {
			log.Fatalf("load objects from db: %v", err)
		}
	} else {
		log.Println("MESHIMAGE_DSN not set, running in memory-only mode")
		nodes = node.NewManager()
		invites = node.NewInviteManager()
		svc = migrator.NewService(nodes, scheduler.Config{
			DefaultMaxUsagePct: 85,
			MinFreeBytes:       minFreeBytes,
		})
	}

	srv := &http.Server{
		Addr:              addr,
		Handler:           native.NewRouter(nodes, svc, invites),
		ReadHeaderTimeout: 10 * time.Second,
	}

	// Background health-check & replica auto-heal loop.
	go func() {
		ticker := time.NewTicker(10 * time.Second)
		defer ticker.Stop()
		for range ticker.C {
			if stale := nodes.MarkStaleOffline(45 * time.Second); len(stale) > 0 {
				log.Printf("marked stale nodes offline: %v", stale)
			}
			if res, err := svc.ReconcileReplicas(context.Background()); err == nil && (res.HealedReplicas > 0 || res.TrimmedReplicas > 0) {
				log.Printf("reconciled replicas: healed=%d trimmed=%d checked=%d", res.HealedReplicas, res.TrimmedReplicas, res.CheckedObjects)
			}
		}
	}()

	log.Printf("meshimage control-plane listening on %s", addr)
	if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Fatalf("server error: %v", err)
	}
}
