package cache

import (
	"container/list"
	"context"
	"io"
	"sync"

	"github.com/liyuliang/meshimage/server/internal/driver"
)

type cacheEntry struct {
	key  string
	size int64
}

// Stats reports LRU cache usage and hit/eviction counters.
type Stats struct {
	QuotaBytes int64 `json:"quota_bytes"`
	UsedBytes  int64 `json:"used_bytes"`
	ItemCount  int   `json:"item_count"`
	Hits       int64 `json:"hits"`
	Misses     int64 `json:"misses"`
	Evictions  int64 `json:"evictions"`
}

// LRUCache manages bounded-quota thumbnail/object caching on top of a StorageDriver (e.g. localcache).
type LRUCache struct {
	mu         sync.Mutex
	quotaBytes int64
	usedBytes  int64
	drv        driver.StorageDriver
	order      *list.List
	items      map[string]*list.Element
	hits       int64
	misses     int64
	evictions  int64
}

// NewLRUCache creates an LRU cache bounded by quotaBytes backed by drv.
func NewLRUCache(quotaBytes int64, drv driver.StorageDriver) *LRUCache {
	return &LRUCache{
		quotaBytes: quotaBytes,
		drv:        drv,
		order:      list.New(),
		items:      make(map[string]*list.Element),
	}
}

// Put writes key into the cache and evicts least-recently-used entries if quotaBytes is exceeded.
func (c *LRUCache) Put(ctx context.Context, key string, r io.Reader, size int64, contentType string) error {
	if err := c.drv.Put(ctx, key, r, size, driver.ObjectMeta{Key: key, SizeBytes: size, ContentType: contentType}); err != nil {
		return err
	}

	c.mu.Lock()
	defer c.mu.Unlock()

	if el, ok := c.items[key]; ok {
		entry := el.Value.(*cacheEntry)
		c.usedBytes -= entry.size
		entry.size = size
		c.usedBytes += size
		c.order.MoveToFront(el)
	} else {
		el := c.order.PushFront(&cacheEntry{key: key, size: size})
		c.items[key] = el
		c.usedBytes += size
	}

	for c.quotaBytes > 0 && c.usedBytes > c.quotaBytes && c.order.Len() > 1 {
		oldest := c.order.Back()
		if oldest == nil {
			break
		}
		entry := oldest.Value.(*cacheEntry)
		c.order.Remove(oldest)
		delete(c.items, entry.key)
		c.usedBytes -= entry.size
		c.evictions++
		_ = c.drv.Delete(ctx, entry.key)
	}
	return nil
}

// Get retrieves key from the cache, promoting it to MRU on hit.
func (c *LRUCache) Get(ctx context.Context, key string) (io.ReadCloser, driver.ObjectMeta, error) {
	rc, meta, err := c.drv.Get(ctx, key, nil)

	c.mu.Lock()
	if err != nil {
		c.misses++
		c.mu.Unlock()
		return nil, driver.ObjectMeta{}, err
	}
	c.hits++
	if el, ok := c.items[key]; ok {
		c.order.MoveToFront(el)
	}
	c.mu.Unlock()
	return rc, meta, nil
}

// Stats returns a snapshot of cache utilization and counters.
func (c *LRUCache) Stats() Stats {
	c.mu.Lock()
	defer c.mu.Unlock()
	return Stats{
		QuotaBytes: c.quotaBytes,
		UsedBytes:  c.usedBytes,
		ItemCount:  len(c.items),
		Hits:       c.hits,
		Misses:     c.misses,
		Evictions:  c.evictions,
	}
}
