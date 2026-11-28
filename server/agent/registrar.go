package agent

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/liyuliang/meshimage/server/internal/control/node"
)

// JoinViaInvite parses an invite URL (e.g. http://127.0.0.1:8080/api/v1/nodes/join?token=...)
// and registers this agent node with the control plane. Returns the base control-plane URL.
func JoinViaInvite(ctx context.Context, inviteURL string, n node.Node) (string, node.Node, error) {
	u, err := url.Parse(strings.TrimSpace(inviteURL))
	if err != nil {
		return "", node.Node{}, fmt.Errorf("parse invite url: %w", err)
	}
	if u.Scheme == "" || u.Host == "" || u.Query().Get("token") == "" {
		return "", node.Node{}, fmt.Errorf("invalid invite url: missing scheme, host, or token")
	}

	body, err := json.Marshal(n)
	if err != nil {
		return "", node.Node{}, err
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, u.String(), bytes.NewReader(body))
	if err != nil {
		return "", node.Node{}, err
	}
	req.Header.Set("Content-Type", "application/json")

	client := &http.Client{Timeout: 15 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return "", node.Node{}, err
	}
	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		msg, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return "", node.Node{}, fmt.Errorf("join rejected (%d): %s", resp.StatusCode, strings.TrimSpace(string(msg)))
	}

	var registered node.Node
	if err := json.NewDecoder(resp.Body).Decode(&registered); err != nil {
		return "", node.Node{}, err
	}

	baseURL := u.Scheme + "://" + u.Host
	return baseURL, registered, nil
}

// SendHeartbeat reports the agent's current disk usage and metrics to the control plane.
func SendHeartbeat(ctx context.Context, controlPlaneURL, nodeID string, hb node.HeartbeatPayload) error {
	body, err := json.Marshal(hb)
	if err != nil {
		return err
	}
	endpoint := strings.TrimRight(controlPlaneURL, "/") + "/api/v1/nodes/" + nodeID + "/heartbeat"
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")

	client := &http.Client{Timeout: 10 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("heartbeat failed (%d)", resp.StatusCode)
	}
	return nil
}
