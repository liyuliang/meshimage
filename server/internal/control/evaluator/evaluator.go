package evaluator

import (
	"fmt"

	"github.com/liyuliang/meshimage/server/internal/control/node"
)

// CheckResult represents one pre-decommission check outcome.
type CheckResult struct {
	Name   string `json:"name"`
	Passed bool   `json:"passed"`
	Detail string `json:"detail"`
}

// Report summarizes whether a node is safe to drain and migrate.
type Report struct {
	NodeID       string        `json:"node_id"`
	RoleMode     node.RoleMode `json:"role_mode"`
	Passed       bool          `json:"passed"`
	SkipMigrate  bool          `json:"skip_migrate"`
	Checks       []CheckResult `json:"checks"`
	EstimatedMin int           `json:"estimated_minutes"`
}

// Input contains cluster state needed to evaluate a node decommission request.
type Input struct {
	Target                  node.Node
	Peers                   []node.Node
	TargetObjectsBytes      int64
	OrphanObjectsCount      int64 // Objects that exist ONLY on Target and Target is unhealthy/offline
	UnplaceableObjectsCount int64 // Objects on Target that have no eligible non-replica peer to migrate to
	DefaultMaxUsagePct      int
	CapacityBufferRatio     float64
	RateLimitMbps           int
}

// Evaluate runs the pre-decommission checks before any data migration is allowed.
func Evaluate(in Input) Report {
	report := Report{
		NodeID:   in.Target.ID,
		RoleMode: in.Target.RoleMode,
	}

	// CACHE_ONLY nodes hold no persistent replicas and can be removed immediately.
	if in.Target.RoleMode == node.RoleCacheOnly {
		report.Passed = true
		report.SkipMigrate = true
		report.Checks = []CheckResult{{
			Name:   "role_check",
			Passed: true,
			Detail: "CACHE_ONLY node holds no persistent data; safe to remove without migration",
		}}
		return report
	}

	if in.DefaultMaxUsagePct <= 0 {
		in.DefaultMaxUsagePct = 85
	}
	if in.CapacityBufferRatio <= 0 {
		in.CapacityBufferRatio = 1.10
	}

	var availableSafeBytes int64
	activeRegions := make(map[string]bool)
	for _, p := range in.Peers {
		if p.ID == in.Target.ID || p.Status != node.StatusActive || !p.SupportsStorage() {
			continue
		}
		activeRegions[p.Region] = true
		capLimit := (p.TotalBytes * int64(p.EffectiveMaxUsagePct(in.DefaultMaxUsagePct))) / 100
		if capLimit > p.UsedBytes {
			availableSafeBytes += capLimit - p.UsedBytes
		}
	}

	requiredBytes := int64(float64(in.TargetObjectsBytes) * in.CapacityBufferRatio)
	capPass := availableSafeBytes >= requiredBytes
	report.Checks = append(report.Checks, CheckResult{
		Name:   "capacity_redundancy",
		Passed: capPass,
		Detail: fmt.Sprintf("available safe bytes=%d, required=%d", availableSafeBytes, requiredBytes),
	})

	domainPass := len(activeRegions) > 0
	report.Checks = append(report.Checks, CheckResult{
		Name:   "failure_domain",
		Passed: domainPass,
		Detail: fmt.Sprintf("remaining active storage regions=%d", len(activeRegions)),
	})

	reachPass := in.OrphanObjectsCount == 0 && in.UnplaceableObjectsCount == 0
	report.Checks = append(report.Checks, CheckResult{
		Name:   "replica_reachability",
		Passed: reachPass,
		Detail: fmt.Sprintf("orphan objects at risk=%d, unplaceable objects=%d", in.OrphanObjectsCount, in.UnplaceableObjectsCount),
	})

	rate := in.RateLimitMbps
	if rate <= 0 {
		rate = 50
	}
	bytesPerMin := int64(rate) * 1024 * 1024 / 8 * 60
	estMin := int(in.TargetObjectsBytes / bytesPerMin)
	if in.TargetObjectsBytes > 0 && estMin == 0 {
		estMin = 1
	}
	report.EstimatedMin = estMin
	report.Checks = append(report.Checks, CheckResult{
		Name:   "bandwidth_estimate",
		Passed: true,
		Detail: fmt.Sprintf("estimated migration duration=%d min at %d Mbps", estMin, rate),
	})

	report.Passed = capPass && domainPass && reachPass
	return report
}
