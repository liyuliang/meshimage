package native

import (
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/liyuliang/meshimage/server/internal/app/album"
)

func registerPrivateAlbumRoutes(
	mux *http.ServeMux,
	appSvc *album.Service,
	resolveActorID func(*http.Request, int64) int64,
) func(token string, expectedUserID int64) bool {
	secret := make([]byte, 32)
	_, _ = rand.Read(secret)

	signPrivateToken := func(userID int64, ttl time.Duration) string {
		exp := time.Now().Add(ttl).Unix()
		payload := base64.RawURLEncoding.EncodeToString([]byte(fmt.Sprintf("%d:%d", userID, exp)))
		mac := hmac.New(sha256.New, secret)
		_, _ = mac.Write([]byte(payload))
		sig := base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
		return payload + "." + sig
	}

	verifyPrivateToken := func(token string, expectedUserID int64) bool {
		parts := strings.Split(strings.TrimSpace(token), ".")
		if len(parts) != 2 {
			return false
		}
		mac := hmac.New(sha256.New, secret)
		_, _ = mac.Write([]byte(parts[0]))
		expectedSig := mac.Sum(nil)
		gotSig, err := base64.RawURLEncoding.DecodeString(parts[1])
		if err != nil || !hmac.Equal(expectedSig, gotSig) {
			return false
		}
		rawPayload, err := base64.RawURLEncoding.DecodeString(parts[0])
		if err != nil {
			return false
		}
		fields := strings.Split(string(rawPayload), ":")
		if len(fields) != 2 {
			return false
		}
		uid, err1 := strconv.ParseInt(fields[0], 10, 64)
		exp, err2 := strconv.ParseInt(fields[1], 10, 64)
		if err1 != nil || err2 != nil || uid != expectedUserID {
			return false
		}
		return time.Now().Unix() <= exp
	}

	mux.HandleFunc("GET /app/v1/albums/private/status", func(w http.ResponseWriter, r *http.Request) {
		uid := resolveActorID(r, 0)
		hasPin, count, err := appSvc.GetPrivateAlbumStatus(uid)
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"has_pin": hasPin,
			"count":   count,
		})
	})

	mux.HandleFunc("POST /app/v1/albums/private/pin", func(w http.ResponseWriter, r *http.Request) {
		uid := resolveActorID(r, 0)
		var req struct {
			OldPin string `json:"old_pin"`
			Pin    string `json:"pin"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if err := appSvc.SetPrivatePin(uid, req.OldPin, req.Pin); err != nil {
			status := http.StatusBadRequest
			if errors.Is(err, album.ErrPermissionDenied) {
				status = http.StatusForbidden
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		tok := signPrivateToken(uid, 15*time.Minute)
		writeJSON(w, http.StatusOK, map[string]any{
			"ok":            true,
			"private_token": tok,
			"expires_in":    900,
		})
	})

	mux.HandleFunc("POST /app/v1/albums/private/unlock", func(w http.ResponseWriter, r *http.Request) {
		uid := resolveActorID(r, 0)
		var req struct {
			Pin string `json:"pin"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if err := appSvc.VerifyPrivatePin(uid, req.Pin); err != nil {
			status := http.StatusForbidden
			if errors.Is(err, album.ErrInvalidInput) {
				status = http.StatusBadRequest
			}
			writeJSON(w, status, map[string]string{"error": err.Error()})
			return
		}
		tok := signPrivateToken(uid, 15*time.Minute)
		writeJSON(w, http.StatusOK, map[string]any{
			"ok":            true,
			"private_token": tok,
			"expires_in":    900,
		})
	})

	mux.HandleFunc("GET /app/v1/albums/private/assets", func(w http.ResponseWriter, r *http.Request) {
		uid := resolveActorID(r, 0)
		tok := r.Header.Get("X-Private-Token")
		if !verifyPrivateToken(tok, uid) {
			writeJSON(w, http.StatusForbidden, map[string]string{"error": "private album locked"})
			return
		}
		assets := appSvc.ListPrivateAssets(uid)
		if assets == nil {
			assets = []*album.MediaAsset{}
		}
		writeJSON(w, http.StatusOK, map[string]any{"assets": assets})
	})

	mux.HandleFunc("POST /app/v1/albums/private/assets", func(w http.ResponseWriter, r *http.Request) {
		uid := resolveActorID(r, 0)
		var req struct {
			AssetIDs  []int64 `json:"asset_ids"`
			IsPrivate bool    `json:"is_private"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if !req.IsPrivate {
			tok := r.Header.Get("X-Private-Token")
			if !verifyPrivateToken(tok, uid) {
				writeJSON(w, http.StatusForbidden, map[string]string{"error": "private album locked"})
				return
			}
		}
		updated, err := appSvc.SetAssetsPrivate(uid, req.AssetIDs, req.IsPrivate)
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"ok":         true,
			"updated":    updated,
			"is_private": req.IsPrivate,
		})
	})

	return verifyPrivateToken
}
