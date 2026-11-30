package auth

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestJWTManager_IssueVerifyAndMiddleware(t *testing.T) {
	mgr := NewJWTManager("test-secret", 1*time.Hour)
	tok, err := mgr.Issue(42, "alice", "iphone-15")
	if err != nil {
		t.Fatalf("Issue failed: %v", err)
	}

	claims, err := mgr.Verify(tok)
	if err != nil || claims.UserID != 42 || claims.Username != "alice" || claims.DeviceID != "iphone-15" {
		t.Fatalf("Verify failed: claims=%+v err=%v", claims, err)
	}

	if _, err := mgr.Verify(tok + "tamper"); !errors.Is(err, ErrInvalidToken) {
		t.Fatalf("expected ErrInvalidToken, got %v", err)
	}

	expiredMgr := NewJWTManager("test-secret", -1*time.Minute)
	expiredMgr.ttl = -1 * time.Minute
	expTok, _ := expiredMgr.Issue(1, "bob", "")
	if _, err := mgr.Verify(expTok); !errors.Is(err, ErrExpiredToken) {
		t.Fatalf("expected ErrExpiredToken, got %v", err)
	}

	protected := mgr.Middleware(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		c, ok := ClaimsFromContext(r.Context())
		if !ok || c.UserID != 42 {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		w.WriteHeader(http.StatusOK)
	}))

	// Missing header -> 401
	req1 := httptest.NewRequest(http.MethodGet, "/protected", nil)
	rec1 := httptest.NewRecorder()
	protected.ServeHTTP(rec1, req1)
	if rec1.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 without token, got %d", rec1.Code)
	}

	// Valid Bearer token -> 200
	req2 := httptest.NewRequest(http.MethodGet, "/protected", nil)
	req2.Header.Set("Authorization", "Bearer "+tok)
	rec2 := httptest.NewRecorder()
	protected.ServeHTTP(rec2, req2)
	if rec2.Code != http.StatusOK {
		t.Fatalf("expected 200 with valid token, got %d", rec2.Code)
	}
}
