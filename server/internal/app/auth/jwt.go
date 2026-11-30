package auth

import (
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"
)

var (
	ErrInvalidToken = errors.New("invalid or malformed token")
	ErrExpiredToken = errors.New("token expired")
)

type ctxKey string

const claimsCtxKey ctxKey = "jwt_claims"

// Claims holds authenticated user and device identity.
type Claims struct {
	UserID   int64  `json:"uid"`
	Username string `json:"sub"`
	DeviceID string `json:"dev,omitempty"`
	Exp      int64  `json:"exp"`
}

// JWTManager issues and verifies HS256 JWT tokens using the Go standard library.
type JWTManager struct {
	secret []byte
	ttl    time.Duration
}

// NewJWTManager creates an HS256 JWT manager.
func NewJWTManager(secret string, ttl time.Duration) *JWTManager {
	if secret == "" {
		secret = "meshimage-dev-jwt-secret"
	}
	if ttl <= 0 {
		ttl = 24 * time.Hour
	}
	return &JWTManager{secret: []byte(secret), ttl: ttl}
}

// Issue generates a signed HS256 JWT string.
func (m *JWTManager) Issue(userID int64, username, deviceID string) (string, error) {
	header := base64.RawURLEncoding.EncodeToString([]byte(`{"alg":"HS256","typ":"JWT"}`))
	payloadBytes, err := json.Marshal(Claims{
		UserID:   userID,
		Username: username,
		DeviceID: deviceID,
		Exp:      time.Now().UTC().Add(m.ttl).Unix(),
	})
	if err != nil {
		return "", err
	}
	payload := base64.RawURLEncoding.EncodeToString(payloadBytes)
	signingInput := header + "." + payload
	sig := m.sign(signingInput)
	return signingInput + "." + sig, nil
}

// Verify validates signature and expiration and returns Claims.
func (m *JWTManager) Verify(token string) (Claims, error) {
	parts := strings.Split(token, ".")
	if len(parts) != 3 {
		return Claims{}, ErrInvalidToken
	}
	signingInput := parts[0] + "." + parts[1]
	expectedSig := m.sign(signingInput)
	if !hmac.Equal([]byte(parts[2]), []byte(expectedSig)) {
		return Claims{}, ErrInvalidToken
	}
	rawPayload, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return Claims{}, ErrInvalidToken
	}
	var c Claims
	if err := json.Unmarshal(rawPayload, &c); err != nil {
		return Claims{}, ErrInvalidToken
	}
	if time.Now().UTC().Unix() > c.Exp {
		return Claims{}, ErrExpiredToken
	}
	return c, nil
}

func (m *JWTManager) sign(input string) string {
	mac := hmac.New(sha256.New, m.secret)
	_, _ = mac.Write([]byte(input))
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

// Middleware enforces Bearer JWT authentication on wrapped handlers.
func (m *JWTManager) Middleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		authHeader := r.Header.Get("Authorization")
		if !strings.HasPrefix(authHeader, "Bearer ") {
			http.Error(w, `{"error":"missing bearer token"}`, http.StatusUnauthorized)
			return
		}
		token := strings.TrimPrefix(authHeader, "Bearer ")
		claims, err := m.Verify(token)
		if err != nil {
			http.Error(w, `{"error":"`+err.Error()+`"}`, http.StatusUnauthorized)
			return
		}
		ctx := context.WithValue(r.Context(), claimsCtxKey, claims)
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}

// ClaimsFromContext extracts verified JWT claims from the request context.
func ClaimsFromContext(ctx context.Context) (Claims, bool) {
	c, ok := ctx.Value(claimsCtxKey).(Claims)
	return c, ok
}
