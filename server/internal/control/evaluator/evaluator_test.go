package evaluator

import (
	"testing"

	"github.com/liyuliang/meshimage/server/internal/control/node"
)

func TestEvaluate_CacheOnlySkipsMigration(t *testing.T) {
	rep := Evaluate(Input{
		Target: node.Node{ID: "ecs-cache", RoleMode: node.RoleCacheOnly},
	})
	if !rep.Passed || !rep.SkipMigrate {
		t.Fatalf("expected cache-only node to pass and skip migration: %+v", rep)
	}
}

func TestEvaluate_BlocksWhenCapacityInsufficient(t *testing.T) {
	const gb = 1024 * 1024 * 1024
	rep := Evaluate(Input{
		Target: node.Node{ID: "src", RoleMode: node.RoleStorageOnly},
		Peers: []node.Node{
			{
				ID:         "dst",
				RoleMode:   node.RoleStorageOnly,
				Region:     "cn-east",
				Status:     node.StatusActive,
				TotalBytes: 100 * gb,
				UsedBytes:  80 * gb, // Only 5GB left under 85% cap
			},
		},
		TargetObjectsBytes: 20 * gb,
	})
	if rep.Passed {
		t.Fatalf("expected evaluation to block when capacity is insufficient")
	}
}
