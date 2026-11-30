package auth

import (
	"context"
	"crypto"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"math/big"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestOIDCVerifier_VerifyRS256TokenAndExchangeCode(t *testing.T) {
	priv, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}

	const kid = "logto-key-1"
	signRS256 := func(claims map[string]any) string {
		hdr, _ := json.Marshal(map[string]string{"alg": "RS256", "typ": "JWT", "kid": kid})
		body, _ := json.Marshal(claims)
		input := base64.RawURLEncoding.EncodeToString(hdr) + "." + base64.RawURLEncoding.EncodeToString(body)
		sum := sha256.Sum256([]byte(input))
		sig, err := rsa.SignPKCS1v15(rand.Reader, priv, crypto.SHA256, sum[:])
		if err != nil {
			t.Fatal(err)
		}
		return input + "." + base64.RawURLEncoding.EncodeToString(sig)
	}

	validTok := signRS256(map[string]any{
		"sub":   "logto_user_42",
		"name":  "alice",
		"email": "alice@example.com",
		"exp":   time.Now().Add(time.Hour).Unix(),
	})

	var srvURL string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/oidc/.well-known/openid-configuration":
			_ = json.NewEncoder(w).Encode(map[string]string{
				"token_endpoint": srvURL + "/oidc/token",
				"jwks_uri":       srvURL + "/oidc/jwks",
			})
		case "/oidc/jwks":
			eBytes := big.NewInt(int64(priv.PublicKey.E)).Bytes()
			_ = json.NewEncoder(w).Encode(map[string]any{
				"keys": []map[string]string{{
					"kty": "RSA",
					"kid": kid,
					"alg": "RS256",
					"n":   base64.RawURLEncoding.EncodeToString(priv.PublicKey.N.Bytes()),
					"e":   base64.RawURLEncoding.EncodeToString(eBytes),
				}},
			})
		case "/oidc/token":
			_ = json.NewEncoder(w).Encode(map[string]string{
				"id_token":     validTok,
				"access_token": validTok,
			})
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer srv.Close()
	srvURL = srv.URL

	v := NewOIDCVerifier(LogtoConfig{
		Endpoint: srv.URL,
		AppID:    "meshimage-web",
	})
	idTok, _, err := v.ExchangeCode(context.Background(), "auth-code-1", "http://localhost:8080/callback", "pkce-verifier")
	if err != nil {
		t.Fatalf("ExchangeCode failed: %v", err)
	}
	claims, err := v.VerifyToken(context.Background(), idTok)
	if err != nil {
		t.Fatalf("VerifyToken failed: %v", err)
	}
	if claims.Sub != "logto_user_42" || claims.Email != "alice@example.com" {
		t.Fatalf("unexpected claims: %+v", claims)
	}
	if _, err := v.VerifyToken(context.Background(), idTok+"tamper"); err == nil {
		t.Fatal("expected tampered OIDC token to fail")
	}
}
