package agent

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"path"
	"strconv"
	"strings"

	"github.com/liyuliang/meshimage/server/internal/driver"
	"github.com/liyuliang/meshimage/server/internal/driver/localcache"
)

// Server exposes the Storage Agent HTTP data-plane API over a local CAS store.
type Server struct {
	store *localcache.Driver
	mux   *http.ServeMux
}

// NewServer creates a Storage Agent HTTP server backed by store.
func NewServer(store *localcache.Driver) *Server {
	s := &Server{
		store: store,
		mux:   http.NewServeMux(),
	}
	s.mux.HandleFunc("GET /cas/v1/health", s.handleHealth)
		s.mux.HandleFunc("PUT /cas/v1/objects/{key...}", s.handlePut)
		s.mux.HandleFunc("GET /cas/v1/objects/{key...}", s.handleGet)
		s.mux.HandleFunc("HEAD /cas/v1/objects/{key...}", s.handleHead)
		s.mux.HandleFunc("DELETE /cas/v1/objects/{key...}", s.handleDelete)
	return s
}

func (s *Server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.mux.ServeHTTP(w, r)
}

func (s *Server) handleHealth(w http.ResponseWriter, r *http.Request) {
	metrics, err := s.store.ProbeHealth(r.Context())
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(metrics)
}

func (s *Server) objectKeyAndHash(r *http.Request) (string, string, bool) {
	key := strings.TrimLeft(strings.TrimSpace(r.PathValue("key")), "/")
	hash := path.Base(key)
	if key == "" || key == "." || strings.Contains(key, "..") || len(hash) != 64 {
		return "", "", false
	}
	return key, hash, true
}

func (s *Server) handlePut(w http.ResponseWriter, r *http.Request) {
	key, expectedHash, ok := s.objectKeyAndHash(r)
	if !ok {
		http.Error(w, "invalid sha256 hash", http.StatusBadRequest)
		return
	}

	// Stream through a Pipe or TeeReader? Read to temp via localcache after verifying hash:
	// Buffer up to a reasonable stream by wrapping r.Body with sha256 verification.
	h := sha256.New()
	pr, pw := io.Pipe()
	errCh := make(chan error, 1)
	go func() {
		defer pw.Close()
		_, err := io.Copy(io.MultiWriter(pw, h), r.Body)
		errCh <- err
	}()

	err := s.store.Put(r.Context(), key, pr, r.ContentLength, driver.ObjectMeta{
		Key:         key,
		ContentType: r.Header.Get("Content-Type"),
	})
	copyErr := <-errCh
	if copyErr != nil {
		http.Error(w, copyErr.Error(), http.StatusBadRequest)
		return
	}
	if err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}

	actualHash := hex.EncodeToString(h.Sum(nil))
	if actualHash != expectedHash {
		_ = s.store.Delete(r.Context(), key)
		http.Error(w, "sha256 mismatch", http.StatusBadRequest)
		return
	}
	w.WriteHeader(http.StatusCreated)
}

func (s *Server) handleGet(w http.ResponseWriter, r *http.Request) {
	key, _, ok := s.objectKeyAndHash(r)
	if !ok {
		http.Error(w, "invalid object key", http.StatusBadRequest)
		return
	}
	rc, meta, err := s.store.Get(r.Context(), key, nil)
	if err != nil {
		if errors.Is(err, driver.ErrNotFound) {
			http.NotFound(w, r)
			return
		}
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	defer rc.Close()

	w.Header().Set("Content-Length", strconv.FormatInt(meta.SizeBytes, 10))
	if meta.ContentType != "" {
		w.Header().Set("Content-Type", meta.ContentType)
	}
	_, _ = io.Copy(w, rc)
}

func (s *Server) handleHead(w http.ResponseWriter, r *http.Request) {
	key, _, ok := s.objectKeyAndHash(r)
	if !ok {
		http.Error(w, "invalid object key", http.StatusBadRequest)
		return
	}
	meta, err := s.store.Stat(r.Context(), key)
	if err != nil {
		if errors.Is(err, driver.ErrNotFound) {
			http.NotFound(w, r)
			return
		}
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	w.Header().Set("Content-Length", strconv.FormatInt(meta.SizeBytes, 10))
	w.WriteHeader(http.StatusOK)
}

func (s *Server) handleDelete(w http.ResponseWriter, r *http.Request) {
	key, _, ok := s.objectKeyAndHash(r)
	if !ok {
		http.Error(w, "invalid object key", http.StatusBadRequest)
		return
	}
if err := s.store.Delete(r.Context(), key); err != nil {
		http.Error(w, err.Error(), http.StatusInternalServerError)
		return
	}
	w.WriteHeader(http.StatusNoContent)
}
