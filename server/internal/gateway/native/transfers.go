package native

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"

	"github.com/liyuliang/meshimage/server/internal/app/album"
	"github.com/liyuliang/meshimage/server/internal/control/migrator"
	"github.com/liyuliang/meshimage/server/internal/driver"
)

type chunkUploadSession struct {
	UploadID        string `json:"upload_id"`
	OwnerID         int64  `json:"owner_id"`
	Namespace       string `json:"namespace,omitempty"`
	Folder          string `json:"folder,omitempty"`
	ObjectHash      string `json:"object_hash"`
	ContentType     string `json:"content_type"`
	TotalSizeBytes  int64  `json:"total_size_bytes"`
	ChunkSize       int64  `json:"chunk_size"`
	TotalChunks     int    `json:"total_chunks"`
	Region          string `json:"region"`
	Replicas        int    `json:"replicas"`
	PinnedStorageID string `json:"pinned_storage_id"`
}

func chunkSessionRoot() string {
	base := os.Getenv("MESHIMAGE_CHUNK_DIR")
	if base == "" {
		base = filepath.Join(os.TempDir(), "meshimage-chunks")
	}
	return base
}

func parseHTTPRange(hdr string, totalSize int64) (start int64, end int64, hasRange bool, valid bool) {
	hdr = strings.TrimSpace(hdr)
	if hdr == "" {
		return 0, totalSize - 1, false, true
	}
	if totalSize <= 0 || !strings.HasPrefix(strings.ToLower(hdr), "bytes=") {
		return 0, 0, true, false
	}
	spec := strings.TrimSpace(hdr[6:])
	if comma := strings.IndexByte(spec, ','); comma >= 0 {
		spec = strings.TrimSpace(spec[:comma])
	}
	dash := strings.IndexByte(spec, '-')
	if dash < 0 {
		return 0, 0, true, false
	}
	left := strings.TrimSpace(spec[:dash])
	right := strings.TrimSpace(spec[dash+1:])
	if left == "" {
		// Suffix byte range: bytes=-500
		suf, err := strconv.ParseInt(right, 10, 64)
		if err != nil || suf <= 0 {
			return 0, 0, true, false
		}
		if suf >= totalSize {
			return 0, totalSize - 1, true, true
		}
		return totalSize - suf, totalSize - 1, true, true
	}
	s, err := strconv.ParseInt(left, 10, 64)
	if err != nil || s < 0 || s >= totalSize {
		return 0, 0, true, false
	}
	e := totalSize - 1
	if right != "" {
		parsedEnd, err := strconv.ParseInt(right, 10, 64)
		if err != nil || parsedEnd < s {
			return 0, 0, true, false
		}
		if parsedEnd < e {
			e = parsedEnd
		}
	}
	return s, e, true, true
}

// serveObjectWithRange serves full objects (200) or byte slices (206 Partial Content) for resumable downloads.
func serveObjectWithRange(w http.ResponseWriter, r *http.Request, svc *migrator.Service, namespace, folder, hash, preferredRegion string) {
	rec, ok := svc.GetObjectMetaInNamespace(namespace, hash)
	if !ok {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": migrator.ErrObjectNotFound.Error()})
		return
	}
	w.Header().Set("Accept-Ranges", "bytes")

	start, end, hasRange, valid := parseHTTPRange(r.Header.Get("Range"), rec.SizeBytes)
	if !valid {
		w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", rec.SizeBytes))
		writeJSON(w, http.StatusRequestedRangeNotSatisfiable, map[string]string{"error": "invalid range"})
		return
	}

	var rangeOpt *driver.ByteRange
	if hasRange {
		rangeOpt = &driver.ByteRange{Offset: start, Length: end - start + 1}
	}
	rc, meta, err := svc.GetObjectRangeInNamespace(r.Context(), namespace, folder, hash, preferredRegion, rangeOpt)
	if err != nil {
		writeJSON(w, http.StatusNotFound, map[string]string{"error": err.Error()})
		return
	}
	defer rc.Close()

	if meta.ContentType != "" {
		w.Header().Set("Content-Type", meta.ContentType)
	}
	if hasRange {
		chunkLen := end - start + 1
		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, rec.SizeBytes))
		w.Header().Set("Content-Length", strconv.FormatInt(chunkLen, 10))
		w.WriteHeader(http.StatusPartialContent)
		_, _ = writeStream(w, io.LimitReader(rc, chunkLen))
		return
	}
	total := meta.SizeBytes
	if total <= 0 {
		total = rec.SizeBytes
	}
	w.Header().Set("Content-Length", strconv.FormatInt(total, 10))
	_, _ = writeStream(w, rc)
}

func registerChunkedTransferRoutes(
	mux *http.ServeMux,
	svc *migrator.Service,
	resolveActorID func(*http.Request, int64) int64,
	authUserFromCtx func(any) (*album.User, bool),
	wrapAuthCtx func(*http.Request) (*album.User, bool),
) {
	_ = authUserFromCtx
	var mu sync.Mutex

	sessionDir := func(uploadID string) string {
		clean := filepath.Base(strings.TrimSpace(uploadID))
		return filepath.Join(chunkSessionRoot(), clean)
	}

	listUploadedChunks := func(sess chunkUploadSession, dir string) ([]int, int64) {
		var uploaded []int
		var uploadedBytes int64
		for i := 0; i < sess.TotalChunks; i++ {
			st, err := os.Stat(filepath.Join(dir, fmt.Sprintf("%d.part", i)))
			if err != nil || st.IsDir() {
				continue
			}
			expected := sess.ChunkSize
			if i == sess.TotalChunks-1 && sess.TotalSizeBytes > 0 {
				rem := sess.TotalSizeBytes - int64(i)*sess.ChunkSize
				if rem > 0 {
					expected = rem
				}
			}
			if st.Size() == expected || (sess.TotalSizeBytes == 0 && st.Size() == 0) {
				uploaded = append(uploaded, i)
				uploadedBytes += st.Size()
			}
		}
		return uploaded, uploadedBytes
	}

	loadSession := func(uploadID string) (chunkUploadSession, string, error) {
		dir := sessionDir(uploadID)
		b, err := os.ReadFile(filepath.Join(dir, "meta.json"))
		if err != nil {
			return chunkUploadSession{}, "", err
		}
		var sess chunkUploadSession
		if err := json.Unmarshal(b, &sess); err != nil {
			return chunkUploadSession{}, "", err
		}
		return sess, dir, nil
	}

	mux.HandleFunc("POST /app/v1/backup/chunks/init", func(w http.ResponseWriter, r *http.Request) {
		var req struct {
			OwnerID         int64  `json:"owner_id"`
			ObjectHash      string `json:"object_hash"`
			ContentType     string `json:"content_type"`
			SizeBytes       int64  `json:"size_bytes"`
			ChunkSize       int64  `json:"chunk_size"`
			Region          string `json:"region"`
			Replicas        int    `json:"replicas"`
			PinnedStorageID string `json:"pinned_storage_id"`
			Variant         string `json:"variant"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		ownerID := resolveActorID(r, req.OwnerID)
		ownerNS := album.UserNamespace(ownerID)
		folder := objectFolderForVariant(req.Variant)
		if u, ok := wrapAuthCtx(r); ok {
			if req.PinnedStorageID == "" {
				req.PinnedStorageID = u.PinnedStorageID
			}
			if req.Region == "" && u.LastLoginRegion != "" && u.LastLoginRegion != "local-lan" && u.LastLoginRegion != "public-unknown" {
				req.Region = u.LastLoginRegion
			}
		}
		if req.ChunkSize <= 0 {
			req.ChunkSize = 512 * 1024 // 512 KB default chunk size for mobile resilience
		}
		if req.ChunkSize < 64*1024 {
			req.ChunkSize = 64 * 1024
		}
		if req.ChunkSize > 8*1024*1024 {
			req.ChunkSize = 8 * 1024 * 1024
		}
		if req.Replicas <= 0 {
			req.Replicas = 2
		}
		if req.ContentType == "" {
			req.ContentType = "application/octet-stream"
		}
		totalChunks := int((req.SizeBytes + req.ChunkSize - 1) / req.ChunkSize)
		if totalChunks < 1 {
			totalChunks = 1
		}

		key := fmt.Sprintf("%d|%s|%s|%s|%d|%d", ownerID, ownerNS, folder, req.ObjectHash, req.SizeBytes, req.ChunkSize)
		sum := sha256.Sum256([]byte(key))
		uploadID := hex.EncodeToString(sum[:12])

		mu.Lock()
		defer mu.Unlock()
		dir := sessionDir(uploadID)
		if err := os.MkdirAll(dir, 0o755); err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
			sess := chunkUploadSession{
				UploadID:        uploadID,
				OwnerID:         ownerID,
				Namespace:       ownerNS,
				Folder:          folder,
				ObjectHash:      req.ObjectHash,
			ContentType:     req.ContentType,
			TotalSizeBytes:  req.SizeBytes,
			ChunkSize:       req.ChunkSize,
			TotalChunks:     totalChunks,
			Region:          req.Region,
			Replicas:        req.Replicas,
			PinnedStorageID: req.PinnedStorageID,
		}
		metaBytes, _ := json.Marshal(sess)
		_ = os.WriteFile(filepath.Join(dir, "meta.json"), metaBytes, 0o644)

		uploaded, uploadedBytes := listUploadedChunks(sess, dir)
		if uploaded == nil {
			uploaded = []int{}
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"upload_id":       uploadID,
			"chunk_size":      sess.ChunkSize,
			"total_chunks":    sess.TotalChunks,
			"uploaded_chunks": uploaded,
			"uploaded_bytes":  uploadedBytes,
		})
	})

	mux.HandleFunc("GET /app/v1/backup/chunks/{uploadId}", func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		sess, dir, err := loadSession(r.PathValue("uploadId"))
		if err != nil {
			mu.Unlock()
			writeJSON(w, http.StatusNotFound, map[string]string{"error": "upload session not found"})
			return
		}
		uploaded, uploadedBytes := listUploadedChunks(sess, dir)
		mu.Unlock()
		if uploaded == nil {
			uploaded = []int{}
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"upload_id":        sess.UploadID,
			"chunk_size":       sess.ChunkSize,
			"total_chunks":     sess.TotalChunks,
			"total_size_bytes": sess.TotalSizeBytes,
			"uploaded_chunks":  uploaded,
			"uploaded_bytes":   uploadedBytes,
		})
	})

	mux.HandleFunc("PUT /app/v1/backup/chunks/{uploadId}/{index}", func(w http.ResponseWriter, r *http.Request) {
		idx, err := strconv.Atoi(r.PathValue("index"))
		if err != nil || idx < 0 {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "invalid chunk index"})
			return
		}
		mu.Lock()
		sess, dir, err := loadSession(r.PathValue("uploadId"))
		mu.Unlock()
		if err != nil {
			writeJSON(w, http.StatusNotFound, map[string]string{"error": "upload session not found"})
			return
		}
		if idx >= sess.TotalChunks {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "chunk index out of range"})
			return
		}
		tmpPath := filepath.Join(dir, fmt.Sprintf("%d.part.tmp", idx))
		finalPath := filepath.Join(dir, fmt.Sprintf("%d.part", idx))
		f, err := os.Create(tmpPath)
		if err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}
		n, cpErr := io.Copy(f, io.LimitReader(r.Body, sess.ChunkSize+1024))
		_ = f.Close()
		if cpErr != nil {
			_ = os.Remove(tmpPath)
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": cpErr.Error()})
			return
		}
		if err := os.Rename(tmpPath, finalPath); err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
			return
		}

		mu.Lock()
		uploaded, uploadedBytes := listUploadedChunks(sess, dir)
		mu.Unlock()
		writeJSON(w, http.StatusOK, map[string]any{
			"upload_id":       sess.UploadID,
			"index":           idx,
			"size_bytes":      n,
			"uploaded_chunks": uploaded,
			"uploaded_bytes":  uploadedBytes,
		})
	})

	mux.HandleFunc("POST /app/v1/backup/chunks/{uploadId}/complete", func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		sess, dir, err := loadSession(r.PathValue("uploadId"))
		if err != nil {
			mu.Unlock()
			writeJSON(w, http.StatusNotFound, map[string]string{"error": "upload session not found"})
			return
		}
		uploaded, _ := listUploadedChunks(sess, dir)
		mu.Unlock()
		if len(uploaded) != sess.TotalChunks {
			writeJSON(w, http.StatusConflict, map[string]any{
				"error":           "missing chunks",
				"uploaded_chunks": uploaded,
				"total_chunks":    sess.TotalChunks,
			})
			return
		}

		var files []*os.File
		var readers []io.Reader
		for i := 0; i < sess.TotalChunks; i++ {
			f, err := os.Open(filepath.Join(dir, fmt.Sprintf("%d.part", i)))
			if err != nil {
				for _, opened := range files {
					_ = opened.Close()
				}
				writeJSON(w, http.StatusInternalServerError, map[string]string{"error": err.Error()})
				return
			}
			files = append(files, f)
			readers = append(readers, f)
		}
		closeAll := func() {
			for _, f := range files {
				_ = f.Close()
			}
		}

		merged := io.MultiReader(readers...)
		var rec *migrator.ObjectRecord
		if sess.PinnedStorageID != "" {
			rec, err = svc.PutObjectToNodeInNamespace(r.Context(), sess.Namespace, sess.Folder, merged, sess.ContentType, sess.PinnedStorageID)
		} else {
			rec, err = svc.PutObjectInNamespace(r.Context(), sess.Namespace, sess.Folder, merged, sess.ContentType, sess.Region, sess.Replicas)
		}
		closeAll()
		if err != nil {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": err.Error()})
			return
		}
		if sess.ObjectHash != "" && rec.Hash != sess.ObjectHash {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "reassembled sha256 mismatch"})
			return
		}
		_ = os.RemoveAll(dir)
		writeJSON(w, http.StatusCreated, rec)
	})
}
