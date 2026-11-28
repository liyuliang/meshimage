package pg

import (
	"context"
	"database/sql"
	"fmt"
	"io/fs"
	"net/url"
	"regexp"
	"sort"
	"strings"

	_ "github.com/jackc/pgx/v5/stdlib"
	"github.com/liyuliang/meshimage/server/internal/store/migrations"
)

var validSchemaRe = regexp.MustCompile(`^[a-zA-Z_][a-zA-Z0-9_]*$`)

// Open connects to PostgreSQL, creates the target schema if missing, sets search_path on every pooled connection,
// and runs embedded SQL migrations idempotently.
func Open(ctx context.Context, dsn string, schema string) (*sql.DB, error) {
	if schema == "" {
		schema = "meshimage"
	}
	if !validSchemaRe.MatchString(schema) {
		return nil, fmt.Errorf("invalid schema name: %q", schema)
	}

	// Step 1: Connect without schema override to ensure schema exists.
	bootstrapDB, err := sql.Open("pgx", dsn)
	if err != nil {
		return nil, fmt.Errorf("open bootstrap pg: %w", err)
	}
	if err := bootstrapDB.PingContext(ctx); err != nil {
		_ = bootstrapDB.Close()
		return nil, fmt.Errorf("ping pg: %w", err)
	}
	if _, err := bootstrapDB.ExecContext(ctx, fmt.Sprintf("CREATE SCHEMA IF NOT EXISTS %s", schema)); err != nil {
		_ = bootstrapDB.Close()
		return nil, fmt.Errorf("create schema %s: %w", schema, err)
	}
	_ = bootstrapDB.Close()

	// Step 2: Re-open pool with search_path pinned to the target schema.
	scopedDSN, err := withSearchPath(dsn, schema)
	if err != nil {
		return nil, err
	}
	db, err := sql.Open("pgx", scopedDSN)
	if err != nil {
		return nil, fmt.Errorf("open scoped pg: %w", err)
	}
	if err := db.PingContext(ctx); err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("ping scoped pg: %w", err)
	}

	if err := runMigrations(ctx, db, schema); err != nil {
		_ = db.Close()
		return nil, err
	}
	return db, nil
}

func withSearchPath(dsn, schema string) (string, error) {
	u, err := url.Parse(dsn)
	if err != nil {
		return "", fmt.Errorf("parse dsn: %w", err)
	}
	q := u.Query()
	q.Set("search_path", schema)
	u.RawQuery = q.Encode()
	return u.String(), nil
}

func runMigrations(ctx context.Context, db *sql.DB, schema string) error {
	entries, err := fs.ReadDir(migrations.FS, ".")
	if err != nil {
		return err
	}
	var files []string
	for _, e := range entries {
		if !e.IsDir() && strings.HasSuffix(e.Name(), ".sql") {
			files = append(files, e.Name())
		}
	}
	sort.Strings(files)

	for _, name := range files {
		raw, err := fs.ReadFile(migrations.FS, name)
		if err != nil {
			return fmt.Errorf("read migration %s: %w", name, err)
		}
		stmt := fmt.Sprintf("SET search_path TO %s;\n%s", schema, string(raw))
		if _, err := db.ExecContext(ctx, stmt); err != nil {
			return fmt.Errorf("execute migration %s: %w", name, err)
		}
	}
	return nil
}
