package scheduler

import (
	"errors"
	"sort"

	"github.com/liyuliang/meshimage/server/internal/control/node"
)

var ErrNoEligibleNodes = errors.New("no eligible storage nodes available")

// Config holds placement constraints for the heterogeneous scheduler.
type Config struct {
	DefaultMaxUsagePct int   // Default 85%
	MinFreeBytes       int64 // Default 5GB
}

// PlacementRequest describes an object write placement request.
type PlacementRequest struct {
	ObjectSizeBytes int64
	PreferredRegion string
	TargetReplicas  int
	PreferHotDisk   bool // True for thumbnails, false for large originals
}

// ComputeWeight calculates a node's dynamic placement score based on free capacity, disk type, bandwidth, and I/O wait.
func ComputeWeight(n node.Node, preferHotDisk bool) float64 {
	if n.TotalBytes <= 0 || n.FreeBytes <= 0 {
		return 0
	}
	freeRatio := float64(n.FreeBytes) / float64(n.TotalBytes)
	capScore := float64(n.FreeBytes) / (1024 * 1024 * 1024) * (0.5 + freeRatio)

	ioScore := 1.0
	switch n.DiskType {
	case node.DiskNVMe:
		if preferHotDisk {
			ioScore = 1.6
		} else {
			ioScore = 1.1
		}
	case node.DiskSSD:
		if preferHotDisk {
			ioScore = 1.3
		} else {
			ioScore = 1.0
		}
	case node.DiskHDD, node.DiskCloudObject:
		if preferHotDisk {
			ioScore = 0.6
		} else {
			ioScore = 1.2
		}
	}
	if n.IOWaitPct > 20 {
		ioScore *= 0.7
	}

	netScore := 1.0
	if n.MaxBWMbps > 0 {
		bwFreeRatio := 1.0 - float64(n.CurrentBWMbps)/float64(n.MaxBWMbps)
		if bwFreeRatio < 0.1 {
			bwFreeRatio = 0.1
		}
		netScore = bwFreeRatio
	}

	return capScore * ioScore * netScore
}

// NodeDecision records why a node was selected or skipped during placement.
type NodeDecision struct {
	NodeID       string  `json:"node_id"`
	Region       string  `json:"region"`
	DiskType     string  `json:"disk_type"`
	FreeBytes    int64   `json:"free_bytes"`
	Eligible     bool    `json:"eligible"`
	RejectReason string  `json:"reject_reason,omitempty"`
	Score        float64 `json:"score"`
	Selected     bool    `json:"selected"`
	SelectReason string  `json:"select_reason"`
}

// SelectTargets selects up to TargetReplicas storage nodes, enforcing the 85% disk cap and cross-region isolation.
func SelectTargets(nodes []node.Node, cfg Config, req PlacementRequest) ([]node.Node, error) {
	selected, _, err := SelectTargetsWithReport(nodes, cfg, req)
	return selected, err
}

// SelectTargetsWithReport selects target nodes and returns per-node scoring and selection reasons.
func SelectTargetsWithReport(nodes []node.Node, cfg Config, req PlacementRequest) ([]node.Node, []NodeDecision, error) {
	if cfg.DefaultMaxUsagePct <= 0 {
		cfg.DefaultMaxUsagePct = 85
	}
	if req.TargetReplicas <= 0 {
		req.TargetReplicas = 1
	}

	type scored struct {
		n     node.Node
		score float64
	}
	var candidates []scored
	var rejected []NodeDecision
	for _, n := range nodes {
		if !n.CanAcceptWrite(req.ObjectSizeBytes, cfg.DefaultMaxUsagePct, cfg.MinFreeBytes) {
			reason := "ineligible"
			switch {
			case !n.SupportsStorage():
				reason = "role_mode does not support persistent storage"
			case n.Status != node.StatusActive:
				reason = "node status is " + string(n.Status)
			case n.FreeBytes-req.ObjectSizeBytes < cfg.MinFreeBytes:
				reason = "free space below min_free_bytes floor"
			default:
				reason = "exceeds max disk usage threshold"
			}
			rejected = append(rejected, NodeDecision{
				NodeID:       n.ID,
				Region:       n.Region,
				DiskType:     string(n.DiskType),
				FreeBytes:    n.FreeBytes,
				Eligible:     false,
				RejectReason: reason,
				SelectReason: "rejected",
			})
			continue
		}
		s := ComputeWeight(n, req.PreferHotDisk)
		if req.PreferredRegion != "" && n.Region == req.PreferredRegion {
			s *= 1.25
		}
		candidates = append(candidates, scored{n: n, score: s})
	}
	if len(candidates) == 0 {
		return nil, rejected, ErrNoEligibleNodes
	}

	sort.Slice(candidates, func(i, j int) bool {
		return candidates[i].score > candidates[j].score
	})

	selected := make([]node.Node, 0, req.TargetReplicas)
	usedRegions := make(map[string]bool)
	usedIDs := make(map[string]bool)

	// Pass 1: maximize region fault-domain diversity.
	for _, c := range candidates {
		if len(selected) >= req.TargetReplicas {
			break
		}
		if usedRegions[c.n.Region] {
			continue
		}
		selected = append(selected, c.n)
		usedRegions[c.n.Region] = true
		usedIDs[c.n.ID] = true
	}

	// Pass 2: fill remaining replicas from best remaining nodes if fewer regions than TargetReplicas exist.
	for _, c := range candidates {
		if len(selected) >= req.TargetReplicas {
			break
		}
		if usedIDs[c.n.ID] {
			continue
		}
		selected = append(selected, c.n)
		usedIDs[c.n.ID] = true
	}

	decisions := make([]NodeDecision, 0, len(candidates)+len(rejected))
	for i, c := range candidates {
		isSel := usedIDs[c.n.ID]
		reason := "not selected (lower score or replica quota full)"
		if !isSel && usedRegions[c.n.Region] {
			reason = "not selected (same region already covered or lower score)"
		}
		if isSel {
			reason = "selected"
		}
		decisions = append(decisions, NodeDecision{
			NodeID:       c.n.ID,
			Region:       c.n.Region,
			DiskType:     string(c.n.DiskType),
			FreeBytes:    c.n.FreeBytes,
			Eligible:     true,
			Score:        float64(int64(c.score*10000)) / 10000,
			Selected:     isSel,
			SelectReason: reason + " (rank " + itoa(i+1) + ")",
		})
	}
	decisions = append(decisions, rejected...)

	return selected, decisions, nil
}

func itoa(v int) string {
	if v == 0 {
		return "0"
	}
	var buf [20]byte
	i := len(buf)
	for v > 0 {
		i--
		buf[i] = byte('0' + v%10)
		v /= 10
	}
	return string(buf[i:])
}
