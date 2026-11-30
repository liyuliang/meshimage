package syncer

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/liyuliang/meshimage/clients/desktop/internal/watcher"
)

// Config configures the desktop sync engine.
type Config struct {
	ServerURL   string
	UserID      int64
	Username    string
	OIDCToken   string
	DeviceID    string
	WatchDir    string
	DownloadDir string
	StateFile   string
	Replicas    int
	Region      string
}

// State persists the incremental sync cursor and uploaded hashes locally.
type State struct {
	LastCursor     int64             `json:"last_cursor"`
	UploadedHashes map[string]string `json:"uploaded_hashes"`
}

// SyncResult summarizes one sync pass.
type SyncResult struct {
	Scanned     int `json:"scanned"`
	DedupHits   int `json:"dedup_hits"`
	Uploaded    int `json:"uploaded"`
	Downloaded  int `json:"downloaded"`
	ArchiveSkip int `json:"archive_skipped"`
}

// Client communicates with the MeshImage control-plane HTTP API.
type Client struct {
	cfg   Config
	http  *http.Client
	token string
}

// NewClient creates a desktop sync client.
func NewClient(cfg Config) *Client {
	if cfg.Replicas <= 0 {
		cfg.Replicas = 2
	}
	if cfg.DeviceID == "" {
		cfg.DeviceID = "desktop-sync"
	}
	return &Client{
		cfg:  cfg,
		http: &http.Client{Timeout: 60 * time.Second},
	}
}

// Login acquires a JWT token from the control plane (using Logto OIDC ID token if provided).
func (c *Client) Login(ctx context.Context) error {
	if c.cfg.OIDCToken != "" {
		var resp struct {
			Token string `json:"token"`
			User  struct {
				ID int64 `json:"id"`
			} `json:"user"`
		}
		if err := c.doJSON(ctx, http.MethodPost, "/app/v1/auth/oidc/callback", map[string]any{
			"id_token": c.cfg.OIDCToken,
		}, &resp); err != nil {
			return err
		}
		c.token = resp.Token
		if resp.User.ID > 0 {
			c.cfg.UserID = resp.User.ID
		}
		return nil
	}
	body := map[string]any{
		"user_id":   c.cfg.UserID,
		"username":  c.cfg.Username,
		"device_id": c.cfg.DeviceID,
	}
	var resp struct {
		Token string `json:"token"`
	}
	if err := c.doJSON(ctx, http.MethodPost, "/app/v1/auth/login", body, &resp); err != nil {
		return err
	}
	c.token = resp.Token
	return nil
}

// RunOnce executes a bidirectional incremental sync pass (local upload + optional remote download).
func (c *Client) RunOnce(ctx context.Context, pullRemote bool) (SyncResult, error) {
	var res SyncResult
	state, err := c.loadState()
	if err != nil {
		return res, err
	}

	if c.token == "" && c.cfg.Username != "" {
		if err := c.Login(ctx); err != nil {
			return res, fmt.Errorf("login: %w", err)
		}
	}

	if c.cfg.WatchDir != "" {
		items, err := watcher.ScanFolder(c.cfg.WatchDir)
		if err != nil {
			return res, fmt.Errorf("scan folder: %w", err)
		}
		res.Scanned = len(items)

		var pending []watcher.ScannedFile
		for _, item := range items {
			if _, ok := state.UploadedHashes[item.SHA256]; !ok {
				pending = append(pending, item)
			}
		}

		if len(pending) > 0 {
			hashes := make([]string, 0, len(pending))
			for _, p := range pending {
				hashes = append(hashes, p.SHA256)
			}
			existing, err := c.batchCheck(ctx, hashes)
			if err != nil {
				return res, err
			}
			uploadPath, err := c.uploadInit(ctx)
			if err != nil {
				return res, err
			}

			for _, item := range pending {
				if existing[item.SHA256] {
					res.DedupHits++
				} else {
					if err := c.uploadFile(ctx, uploadPath, item.Path); err != nil {
						return res, fmt.Errorf("upload %s: %w", item.Path, err)
					}
					res.Uploaded++
				}
				if err := c.commitAsset(ctx, item); err != nil {
					return res, fmt.Errorf("commit %s: %w", item.Path, err)
				}
				state.UploadedHashes[item.SHA256] = item.Path
			}
		}
	}

	if pullRemote && c.cfg.DownloadDir != "" {
		if err := os.MkdirAll(c.cfg.DownloadDir, 0o755); err != nil {
			return res, err
		}
		assets, err := c.syncAlbums(ctx, state.LastCursor)
		if err != nil {
			return res, err
		}
		for _, a := range assets {
			if a.ID > state.LastCursor {
				state.LastCursor = a.ID
			}
			if a.StorageTier == "ARCHIVE" && a.RestoreStatus != "RESTORED" {
				res.ArchiveSkip++
				continue
			}
			target := filepath.Join(c.cfg.DownloadDir, filepath.Base(a.OriginalFilename))
			if err := c.downloadOriginal(ctx, a.ID, target); err != nil {
				return res, err
			}
			res.Downloaded++
		}
	}

	if err := c.saveState(state); err != nil {
		return res, err
	}
	return res, nil
}

type remoteAsset struct {
	ID               int64  `json:"id"`
	OriginalFilename string `json:"original_filename"`
	StorageTier      string `json:"storage_tier"`
	RestoreStatus    string `json:"restore_status"`
}

func (c *Client) batchCheck(ctx context.Context, hashes []string) (map[string]bool, error) {
	var resp struct {
		Existing []string `json:"existing"`
	}
	if err := c.doJSON(ctx, http.MethodPost, "/app/v1/backup/batch-check", map[string]any{"hashes": hashes}, &resp); err != nil {
		return nil, err
	}
	out := make(map[string]bool, len(resp.Existing))
	for _, h := range resp.Existing {
		out[h] = true
	}
	return out, nil
}

func (c *Client) uploadInit(ctx context.Context) (string, error) {
	var resp struct {
		UploadPath string `json:"upload_path"`
	}
	err := c.doJSON(ctx, http.MethodPost, "/app/v1/backup/upload-init", map[string]any{
		"region":   c.cfg.Region,
		"replicas": c.cfg.Replicas,
	}, &resp)
	return resp.UploadPath, err
}

func (c *Client) uploadFile(ctx context.Context, uploadPath, filePath string) error {
	f, err := os.Open(filePath)
	if err != nil {
		return err
	}
	defer f.Close()

	req, err := http.NewRequestWithContext(ctx, http.MethodPut, strings.TrimRight(c.cfg.ServerURL, "/")+uploadPath, f)
	if err != nil {
		return err
	}
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	req.Header.Set("Content-Type", "application/octet-stream")
	resp, err := c.http.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		raw, _ := io.ReadAll(resp.Body)
		return fmt.Errorf("HTTP %d: %s", resp.StatusCode, string(raw))
	}
	return nil
}

func (c *Client) commitAsset(ctx context.Context, item watcher.ScannedFile) error {
	mediaType := "IMAGE"
	ext := strings.ToLower(filepath.Ext(item.Path))
	if ext == ".mp4" || ext == ".mov" {
		mediaType = "VIDEO"
	}
	payload := map[string]any{
		"owner_id":            c.cfg.UserID,
		"original_filename":   filepath.Base(item.Path),
		"media_type":          mediaType,
		"primary_object_hash": item.SHA256,
		"size_bytes":          item.SizeBytes,
		"is_screenshot":       strings.Contains(strings.ToLower(filepath.Base(item.Path)), "screenshot"),
	}
	return c.doJSON(ctx, http.MethodPost, "/app/v1/backup/commit", payload, nil)
}

func (c *Client) syncAlbums(ctx context.Context, cursor int64) ([]remoteAsset, error) {
	path := fmt.Sprintf("/app/v1/albums/sync?user_id=%d&cursor=%d", c.cfg.UserID, cursor)
	var resp struct {
		Assets []remoteAsset `json:"assets"`
	}
	if err := c.doJSON(ctx, http.MethodGet, path, nil, &resp); err != nil {
		return nil, err
	}
	return resp.Assets, nil
}

func (c *Client) downloadOriginal(ctx context.Context, assetID int64, target string) error {
	url := fmt.Sprintf("%s/media/v1/assets/%d/original", strings.TrimRight(c.cfg.ServerURL, "/"), assetID)
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return err
	}
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		return fmt.Errorf("download asset %d HTTP %d", assetID, resp.StatusCode)
	}
	out, err := os.Create(target)
	if err != nil {
		return err
	}
	defer out.Close()
	_, err = io.Copy(out, resp.Body)
	return err
}

func (c *Client) doJSON(ctx context.Context, method, path string, in, out any) error {
	var body io.Reader
	if in != nil {
		raw, err := json.Marshal(in)
		if err != nil {
			return err
		}
		body = bytes.NewReader(raw)
	}
	req, err := http.NewRequestWithContext(ctx, method, strings.TrimRight(c.cfg.ServerURL, "/")+path, body)
	if err != nil {
		return err
	}
	if in != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if c.token != "" {
		req.Header.Set("Authorization", "Bearer "+c.token)
	}
	resp, err := c.http.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(resp.Body)
	if err != nil {
		return err
	}
	if resp.StatusCode >= 300 {
		return fmt.Errorf("HTTP %d: %s", resp.StatusCode, string(raw))
	}
	if out != nil && len(raw) > 0 {
		return json.Unmarshal(raw, out)
	}
	return nil
}

func (c *Client) loadState() (State, error) {
	s := State{UploadedHashes: make(map[string]string)}
	if c.cfg.StateFile == "" {
		return s, nil
	}
	raw, err := os.ReadFile(c.cfg.StateFile)
	if os.IsNotExist(err) {
		return s, nil
	}
	if err != nil {
		return s, err
	}
	if err := json.Unmarshal(raw, &s); err != nil {
		return s, err
	}
	if s.UploadedHashes == nil {
		s.UploadedHashes = make(map[string]string)
	}
	return s, nil
}

// HotUpdateResult holds the server hot-config manifest and latest desktop release info.
type HotUpdateResult struct {
	Platform          string `json:"platform"`
	LatestVersion     string `json:"latest_version"`
	BuildTime         string `json:"build_time"`
	HasUpdate         bool   `json:"has_update"`
	DownloadURL       string `json:"download_url"`
	ReleasePageURL    string `json:"release_page_url"`
	HotUpdateManifest struct {
		ConfigVersion     int    `json:"config_version"`
		Announcement      string `json:"announcement"`
		GalleryPageSize   int    `json:"gallery_page_size"`
		UploadConcurrency int    `json:"upload_concurrency"`
		AutoSyncWifiOnly  bool   `json:"auto_sync_wifi_only"`
	} `json:"hot_update_manifest"`
}

// CheckHotUpdate pulls hot-update configuration and checks for newer GitHub Release binaries.
func (c *Client) CheckHotUpdate(ctx context.Context, currentVersion string) (*HotUpdateResult, error) {
	path := fmt.Sprintf("/api/v1/app/update?platform=desktop&current_version=%s", currentVersion)
	var out HotUpdateResult
	if err := c.doJSON(ctx, http.MethodGet, path, nil, &out); err != nil {
		return nil, err
	}
	if c.cfg.StateFile != "" {
		hotPath := c.cfg.StateFile + ".hot.json"
		if raw, err := json.MarshalIndent(out.HotUpdateManifest, "", "  "); err == nil {
			_ = os.WriteFile(hotPath, raw, 0o644)
		}
	}
	return &out, nil
}

func (c *Client) saveState(s State) error {
	if c.cfg.StateFile == "" {
		return nil
	}
	raw, err := json.MarshalIndent(s, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(c.cfg.StateFile, raw, 0o644)
}
