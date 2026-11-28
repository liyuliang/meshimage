package agent

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/liyuliang/meshimage/server/internal/control/node"
)

func TestRegistrar_JoinViaInviteAndSendHeartbeat(t *testing.T) {
	ctx := context.Background()

	// Invalid URL / missing token must fail before HTTP call.
	if _, _, err := JoinViaInvite(ctx, "://bad-url", node.Node{ID: "n1"}); err == nil {
		t.Fatalf("expected parse error for invalid URL")
	}
	if _, _, err := JoinViaInvite(ctx, "http://127.0.0.1:8080/api/v1/nodes/join", node.Node{ID: "n1"}); err == nil {
		t.Fatalf("expected error when token is missing")
	}

	mux := http.NewServeMux()
	mux.HandleFunc("POST /api/v1/nodes/join", func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("token") == "bad" {
			http.Error(w, "invalid token", http.StatusForbidden)
			return
		}
		var n node.Node
		_ = json.NewDecoder(r.Body).Decode(&n)
		n.Status = node.StatusActive
		w.WriteHeader(http.StatusCreated)
		_ = json.NewEncoder(w).Encode(n)
	})
	mux.HandleFunc("POST /api/v1/nodes/n1/heartbeat", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusOK)
	})
	mux.HandleFunc("POST /api/v1/nodes/missing/heartbeat", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNotFound)
	})

	srv := httptest.NewServer(mux)
	defer srv.Close()

	if _, _, err := JoinViaInvite(ctx, srv.URL+"/api/v1/nodes/join?token=bad", node.Node{ID: "n1"}); err == nil {
		t.Fatalf("expected rejection on 403")
	}

	base, reg, err := JoinViaInvite(ctx, srv.URL+"/api/v1/nodes/join?token=ok", node.Node{ID: "n1", Region: "cn-east"})
	if err != nil || base != srv.URL || reg.Status != node.StatusActive {
		t.Fatalf("JoinViaInvite failed: base=%s reg=%+v err=%v", base, reg, err)
	}

	if err := SendHeartbeat(ctx, base, "n1", node.HeartbeatPayload{UsedBytes: 10, FreeBytes: 90}); err != nil {
		t.Fatalf("SendHeartbeat failed: %v", err)
	}
	if err := SendHeartbeat(ctx, base, "missing", node.HeartbeatPayload{}); err == nil {
		t.Fatalf("expected heartbeat 404 error")
	}
}
