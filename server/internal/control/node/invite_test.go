package node

import (
	"errors"
	"strings"
	"testing"
	"time"
)

func TestInviteManager_CreateConsumeAndExhaust(t *testing.T) {
	im := NewInviteManager()
	inv, err := im.Create("http://127.0.0.1:8080", CreateInviteRequest{
		Region:           "cn-east",
		RoleMode:         RoleStorageOnly,
		MaxUses:          2,
		ExpiresInMinutes: 10,
	})
	if err != nil {
		t.Fatalf("Create invite failed: %v", err)
	}
	if !strings.HasPrefix(inv.InviteURL, "http://127.0.0.1:8080/api/v1/nodes/join?token=") {
		t.Fatalf("unexpected invite_url: %s", inv.InviteURL)
	}

	if _, err := im.Consume(inv.Token); err != nil {
		t.Fatalf("first consume failed: %v", err)
	}
	if _, err := im.Consume(inv.Token); err != nil {
		t.Fatalf("second consume failed: %v", err)
	}
	if _, err := im.Consume(inv.Token); !errors.Is(err, ErrInviteExhausted) {
		t.Fatalf("expected ErrInviteExhausted, got %v", err)
	}
}

func TestInviteManager_ExpiredToken(t *testing.T) {
	im := NewInviteManager()
	inv, err := im.Create("http://127.0.0.1:8080", CreateInviteRequest{MaxUses: 1, ExpiresInMinutes: 10})
	if err != nil {
		t.Fatalf("Create failed: %v", err)
	}
	im.mu.Lock()
	im.invites[inv.Token].ExpiresAt = time.Now().UTC().Add(-1 * time.Minute)
	im.mu.Unlock()

	if _, err := im.Consume(inv.Token); !errors.Is(err, ErrInviteExpired) {
		t.Fatalf("expected ErrInviteExpired, got %v", err)
	}
	if _, err := im.Consume("nonexistent-token"); !errors.Is(err, ErrInviteNotFound) {
		t.Fatalf("expected ErrInviteNotFound, got %v", err)
	}
}
