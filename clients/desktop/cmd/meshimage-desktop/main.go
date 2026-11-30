package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"os/signal"
	"syscall"
	"time"

	"github.com/liyuliang/meshimage/clients/desktop/internal/syncer"
)

var (
	Version   = "1.0.0"
	BuildTime = "dev"
)

func main() {
	showVersion := flag.Bool("version", false, "Print version and build time")
	serverURL := flag.String("server", "http://127.0.0.1:8080", "Control plane base URL")
	dir := flag.String("dir", ".", "Local photo folder to watch and sync")
	dlDir := flag.String("download-dir", "", "Optional directory to pull remote originals")
	userID := flag.Int64("user-id", 1, "MeshImage user ID")
	username := flag.String("username", "desktop", "MeshImage username")
	oidcToken := flag.String("oidc-token", "", "Optional Logto OIDC ID token")
	stateFile := flag.String("state", ".meshimage-sync-state.json", "Incremental sync state file")
	interval := flag.Duration("interval", 0, "Polling sync interval (0 runs once and exits)")
	pull := flag.Bool("pull", false, "Also pull remote standard-tier originals")
	flag.Parse()

	if *showVersion {
		fmt.Printf("meshimage-desktop %s (built %s)\n", Version, BuildTime)
		return
	}

	client := syncer.NewClient(syncer.Config{
		ServerURL:   *serverURL,
		UserID:      *userID,
		Username:    *username,
		OIDCToken:   *oidcToken,
		WatchDir:    *dir,
		DownloadDir: *dlDir,
		StateFile:   *stateFile,
	})

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	if upd, err := client.CheckHotUpdate(ctx, Version); err == nil {
		log.Printf("[hot-update] config_v=%d announcement=%q", upd.HotUpdateManifest.ConfigVersion, upd.HotUpdateManifest.Announcement)
		if upd.HasUpdate {
			log.Printf("[update] new desktop release available: %s -> %s", upd.LatestVersion, upd.DownloadURL)
		}
	}

	runPass := func() {
		res, err := client.RunOnce(ctx, *pull)
		if err != nil {
			log.Printf("sync error: %v", err)
			return
		}
		fmt.Printf("[%s] scanned=%d dedup=%d uploaded=%d downloaded=%d archive_skipped=%d\n",
			time.Now().Format("15:04:05"), res.Scanned, res.DedupHits, res.Uploaded, res.Downloaded, res.ArchiveSkip)
	}

	runPass()
	if *interval <= 0 {
		return
	}

	ticker := time.NewTicker(*interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			runPass()
		}
	}
}
