package auth

import (
	"context"
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/sha512"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

// LogtoConfig configures Logto OIDC integration.
type LogtoConfig struct {
	Endpoint  string `json:"endpoint"`
	AppID     string `json:"app_id"`
	AppSecret string `json:"-"`
	Resource  string `json:"resource,omitempty"`
}

// OIDCClaims represents verified identity claims extracted from a Logto JWT.
type OIDCClaims struct {
	Sub     string `json:"sub"`
	Iss     string `json:"iss"`
	Name    string `json:"name"`
	Email   string `json:"email"`
	Picture string `json:"picture"`
	Exp     int64  `json:"exp"`
}

type jwkKey struct {
	Kty string `json:"kty"`
	Kid string `json:"kid"`
	Alg string `json:"alg"`
	Use string `json:"use"`
	N   string `json:"n"`
	E   string `json:"e"`
	Crv string `json:"crv"`
	X   string `json:"x"`
	Y   string `json:"y"`
}

// OIDCVerifier verifies Logto OIDC ID/Access tokens against cached JWKS keys
// and handles Authorization Code + PKCE token exchange.
type OIDCVerifier struct {
	cfg        LogtoConfig
	httpClient *http.Client

	mu       sync.RWMutex
	keys     map[string]any
	jwksAt   time.Time
	jwksURI  string
	tokenURI string
}

// NewOIDCVerifier initializes a Logto OIDC verifier.
func NewOIDCVerifier(cfg LogtoConfig) *OIDCVerifier {
	cfg.Endpoint = strings.TrimRight(cfg.Endpoint, "/")
	return &OIDCVerifier{
		cfg:        cfg,
		httpClient: &http.Client{Timeout: 10 * time.Second},
		keys:       make(map[string]any),
	}
}

// Enabled reports whether Logto OIDC is configured.
func (v *OIDCVerifier) Enabled() bool {
	return v != nil && v.cfg.Endpoint != "" && v.cfg.AppID != ""
}

// PublicConfig returns client-safe OIDC metadata (without AppSecret).
func (v *OIDCVerifier) PublicConfig() map[string]any {
	if !v.Enabled() {
		return map[string]any{"enabled": false}
	}
	return map[string]any{
		"enabled":  true,
		"endpoint": v.cfg.Endpoint,
		"app_id":   v.cfg.AppID,
		"resource": v.cfg.Resource,
	}
}

// SetHTTPClient overrides the HTTP client (useful for unit tests).
func (v *OIDCVerifier) SetHTTPClient(c *http.Client) {
	if c != nil {
		v.httpClient = c
	}
}

// ExchangeCode exchanges an OAuth2 Authorization Code (+ optional PKCE verifier) at Logto's token endpoint.
func (v *OIDCVerifier) ExchangeCode(ctx context.Context, code, redirectURI, codeVerifier string) (idToken, accessToken string, err error) {
	if !v.Enabled() {
		return "", "", errors.New("logto oidc is not configured")
	}
	tokenURL, _, err := v.discover(ctx)
	if err != nil {
		return "", "", err
	}
	form := url.Values{
		"grant_type":   {"authorization_code"},
		"code":         {code},
		"redirect_uri": {redirectURI},
		"client_id":    {v.cfg.AppID},
	}
	if v.cfg.AppSecret != "" {
		form.Set("client_secret", v.cfg.AppSecret)
	}
	if codeVerifier != "" {
		form.Set("code_verifier", codeVerifier)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, tokenURL, strings.NewReader(form.Encode()))
	if err != nil {
		return "", "", err
	}
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	resp, err := v.httpClient.Do(req)
	if err != nil {
		return "", "", err
	}
	defer resp.Body.Close()

	var tokResp struct {
		IDToken     string `json:"id_token"`
		AccessToken string `json:"access_token"`
		Error       string `json:"error"`
		ErrorDesc   string `json:"error_description"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&tokResp); err != nil {
		return "", "", err
	}
	if resp.StatusCode >= 300 || tokResp.Error != "" {
		return "", "", fmt.Errorf("logto token exchange failed (%d): %s %s", resp.StatusCode, tokResp.Error, tokResp.ErrorDesc)
	}
	return tokResp.IDToken, tokResp.AccessToken, nil
}

// VerifyToken verifies an OIDC JWT signature using Logto's JWKS and returns claims.
func (v *OIDCVerifier) VerifyToken(ctx context.Context, tokenStr string) (*OIDCClaims, error) {
	if !v.Enabled() {
		return nil, errors.New("logto oidc is not configured")
	}
	parts := strings.Split(tokenStr, ".")
	if len(parts) != 3 {
		return nil, ErrInvalidToken
	}
	hdrBytes, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil {
		return nil, ErrInvalidToken
	}
	var hdr struct {
		Alg string `json:"alg"`
		Kid string `json:"kid"`
	}
	if err := json.Unmarshal(hdrBytes, &hdr); err != nil {
		return nil, ErrInvalidToken
	}
	payloadBytes, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return nil, ErrInvalidToken
	}
	sig, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil {
		return nil, ErrInvalidToken
	}

	pubKey, err := v.getKey(ctx, hdr.Kid)
	if err != nil {
		return nil, err
	}
	signedInput := []byte(parts[0] + "." + parts[1])
	sum := sha256.Sum256(signedInput)

	switch hdr.Alg {
	case "RS256":
		rsaPub, ok := pubKey.(*rsa.PublicKey)
		if !ok {
			return nil, ErrInvalidToken
		}
		if err := rsa.VerifyPKCS1v15(rsaPub, crypto.SHA256, sum[:], sig); err != nil {
			return nil, ErrInvalidToken
		}
	case "ES256":
		ecPub, ok := pubKey.(*ecdsa.PublicKey)
		if !ok || len(sig) != 64 {
			return nil, ErrInvalidToken
		}
		r := new(big.Int).SetBytes(sig[:32])
		s := new(big.Int).SetBytes(sig[32:])
		if !ecdsa.Verify(ecPub, sum[:], r, s) {
			return nil, ErrInvalidToken
		}
	case "ES384":
		ecPub, ok := pubKey.(*ecdsa.PublicKey)
		if !ok || len(sig) != 96 {
			return nil, ErrInvalidToken
		}
		sum384 := sha512.Sum384(signedInput)
		r := new(big.Int).SetBytes(sig[:48])
		s := new(big.Int).SetBytes(sig[48:])
		if !ecdsa.Verify(ecPub, sum384[:], r, s) {
			return nil, ErrInvalidToken
		}
	default:
		return nil, fmt.Errorf("unsupported OIDC alg: %s", hdr.Alg)
	}

	var claims OIDCClaims
	if err := json.Unmarshal(payloadBytes, &claims); err != nil {
		return nil, ErrInvalidToken
	}
	if claims.Sub == "" {
		return nil, ErrInvalidToken
	}
	if claims.Exp > 0 && time.Now().Unix() > claims.Exp {
		return nil, ErrExpiredToken
	}
	return &claims, nil
}

func (v *OIDCVerifier) discover(ctx context.Context) (tokenURL, jwksURL string, err error) {
	v.mu.RLock()
	t, j := v.tokenURI, v.jwksURI
	v.mu.RUnlock()
	if t != "" && j != "" {
		return t, j, nil
	}

	wellKnown := v.cfg.Endpoint + "/oidc/.well-known/openid-configuration"
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, wellKnown, nil)
	if err != nil {
		return "", "", err
	}
	resp, err := v.httpClient.Do(req)
	if err != nil {
		return "", "", err
	}
	defer resp.Body.Close()

	if resp.StatusCode >= 300 {
		// Fallback to standard Logto endpoints
		t = v.cfg.Endpoint + "/oidc/token"
		j = v.cfg.Endpoint + "/oidc/jwks"
	} else {
		var meta struct {
			TokenEndpoint string `json:"token_endpoint"`
			JWKSURI       string `json:"jwks_uri"`
		}
		if err := json.NewDecoder(resp.Body).Decode(&meta); err != nil {
			return "", "", err
		}
		t = meta.TokenEndpoint
		j = meta.JWKSURI
	}

	v.mu.Lock()
	v.tokenURI = t
	v.jwksURI = j
	v.mu.Unlock()
	return t, j, nil
}

func (v *OIDCVerifier) getKey(ctx context.Context, kid string) (any, error) {
	v.mu.RLock()
	k, ok := v.keys[kid]
	fresh := time.Since(v.jwksAt) < 10*time.Minute
	v.mu.RUnlock()
	if ok && fresh {
		return k, nil
	}

	_, jwksURL, err := v.discover(ctx)
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, jwksURL, nil)
	if err != nil {
		return nil, err
	}
	resp, err := v.httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	var doc struct {
		Keys []jwkKey `json:"keys"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&doc); err != nil {
		return nil, err
	}

	parsed := make(map[string]any, len(doc.Keys))
	for _, raw := range doc.Keys {
		if pk, err := parseJWK(raw); err == nil {
			parsed[raw.Kid] = pk
		}
	}

	v.mu.Lock()
	v.keys = parsed
	v.jwksAt = time.Now()
	v.mu.Unlock()

	if k, ok := parsed[kid]; ok {
		return k, nil
	}
	return nil, ErrInvalidToken
}

func parseJWK(j jwkKey) (any, error) {
	switch j.Kty {
	case "RSA":
		nb, err := base64.RawURLEncoding.DecodeString(j.N)
		if err != nil {
			return nil, err
		}
		eb, err := base64.RawURLEncoding.DecodeString(j.E)
		if err != nil {
			return nil, err
		}
		var e int
		for _, b := range eb {
			e = (e << 8) + int(b)
		}
		return &rsa.PublicKey{
			N: new(big.Int).SetBytes(nb),
			E: e,
		}, nil
	case "EC":
		var curve elliptic.Curve
		switch j.Crv {
		case "P-256":
			curve = elliptic.P256()
		case "P-384":
			curve = elliptic.P384()
		default:
			return nil, fmt.Errorf("unsupported curve: %s", j.Crv)
		}
		xb, err := base64.RawURLEncoding.DecodeString(j.X)
		if err != nil {
			return nil, err
		}
		yb, err := base64.RawURLEncoding.DecodeString(j.Y)
		if err != nil {
			return nil, err
		}
		return &ecdsa.PublicKey{
			Curve: curve,
			X:     new(big.Int).SetBytes(xb),
			Y:     new(big.Int).SetBytes(yb),
		}, nil
	default:
		return nil, fmt.Errorf("unsupported JWK kty: %s", j.Kty)
	}
}
