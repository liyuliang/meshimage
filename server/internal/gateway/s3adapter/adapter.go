package s3adapter

import (
	"encoding/xml"
	"errors"
	"io"
	"net/http"
	"strconv"
	"strings"
	"sync"

	"github.com/liyuliang/meshimage/server/internal/control/migrator"
)

// ListBucketResult is the S3 ListObjectsV2 XML response payload.
type ListBucketResult struct {
	XMLName  xml.Name   `xml:"ListBucketResult"`
	Name     string     `xml:"Name"`
	Prefix   string     `xml:"Prefix"`
	KeyCount int        `xml:"KeyCount"`
	Contents []S3Object `xml:"Contents"`
}

// S3Object represents one object entry inside ListObjectsV2.
type S3Object struct {
	Key  string `xml:"Key"`
	Size int64  `xml:"Size"`
	ETag string `xml:"ETag"`
}

// Handler adapts S3-compatible HTTP requests (PutObject/GetObject/HeadObject/DeleteObject/ListObjectsV2)
// onto the MeshImage migrator.Service.
type Handler struct {
	svc      *migrator.Service
	replicas int
	mu       sync.RWMutex
	keyMap   map[string]map[string]string // bucket -> key -> sha256 hash
}

// NewHandler creates an S3-compatible HTTP adapter.
func NewHandler(svc *migrator.Service, defaultReplicas int) *Handler {
	if defaultReplicas <= 0 {
		defaultReplicas = 2
	}
	return &Handler{
		svc:      svc,
		replicas: defaultReplicas,
		keyMap:   make(map[string]map[string]string),
	}
}

func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	trimmed := strings.TrimPrefix(r.URL.Path, "/")
	parts := strings.SplitN(trimmed, "/", 2)
	bucket := parts[0]
	if bucket == "" {
		http.Error(w, "missing bucket", http.StatusBadRequest)
		return
	}

	if len(parts) == 1 || parts[1] == "" {
		if r.Method == http.MethodGet {
			h.handleList(w, r, bucket)
			return
		}
		http.Error(w, "method not allowed on bucket", http.StatusMethodNotAllowed)
		return
	}
	key := parts[1]

	switch r.Method {
	case http.MethodPut:
		rec, err := h.svc.PutObject(r.Context(), r.Body, r.Header.Get("Content-Type"), r.Header.Get("X-Mesh-Region"), h.replicas)
		if err != nil {
			http.Error(w, err.Error(), http.StatusBadRequest)
			return
		}
		h.mu.Lock()
		if h.keyMap[bucket] == nil {
			h.keyMap[bucket] = make(map[string]string)
		}
		h.keyMap[bucket][key] = rec.Hash
		h.mu.Unlock()
		w.Header().Set("ETag", `"`+rec.Hash+`"`)
		w.WriteHeader(http.StatusOK)

	case http.MethodGet, http.MethodHead:
		h.mu.RLock()
		hash := ""
		if m := h.keyMap[bucket]; m != nil {
			hash = m[key]
		}
		h.mu.RUnlock()
		if hash == "" {
			http.NotFound(w, r)
			return
		}
		rc, meta, err := h.svc.GetObject(r.Context(), hash, r.Header.Get("X-Mesh-Region"))
		if err != nil {
			if errors.Is(err, migrator.ErrObjectNotFound) {
				http.NotFound(w, r)
				return
			}
			http.Error(w, err.Error(), http.StatusInternalServerError)
			return
		}
		defer rc.Close()

		w.Header().Set("ETag", `"`+hash+`"`)
		w.Header().Set("Content-Length", strconv.FormatInt(meta.SizeBytes, 10))
		if meta.ContentType != "" {
			w.Header().Set("Content-Type", meta.ContentType)
		}
		if r.Method == http.MethodGet {
			_, _ = io.Copy(w, rc)
		}

	case http.MethodDelete:
		h.mu.Lock()
		if m := h.keyMap[bucket]; m != nil {
			delete(m, key)
		}
		h.mu.Unlock()
		w.WriteHeader(http.StatusNoContent)

	default:
		http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
	}
}

func (h *Handler) handleList(w http.ResponseWriter, r *http.Request, bucket string) {
	prefix := r.URL.Query().Get("prefix")
	h.mu.RLock()
	keys := make(map[string]string, len(h.keyMap[bucket]))
	for k, v := range h.keyMap[bucket] {
		if prefix == "" || strings.HasPrefix(k, prefix) {
			keys[k] = v
		}
	}
	h.mu.RUnlock()

	sizeByHash := make(map[string]int64)
	for _, rec := range h.svc.ListObjects() {
		sizeByHash[rec.Hash] = rec.SizeBytes
	}

	res := ListBucketResult{
		Name:   bucket,
		Prefix: prefix,
	}
	for k, hash := range keys {
		res.Contents = append(res.Contents, S3Object{
			Key:  k,
			Size: sizeByHash[hash],
			ETag: `"` + hash + `"`,
		})
	}
	res.KeyCount = len(res.Contents)

	w.Header().Set("Content-Type", "application/xml; charset=utf-8")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte(xml.Header))
	_ = xml.NewEncoder(w).Encode(res)
}
