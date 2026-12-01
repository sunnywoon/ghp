// Package db provides PostgreSQL database/sql connections and health checks via
// environment variables.
package db

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"regexp"
	"strings"
	"time"

	_ "github.com/jackc/pgx/v5/stdlib"
)

const (
	// EnvVar is the environment variable holding the PostgreSQL DSN.
	EnvVar = "DATABASE_URL"
	// DriverName is the database/sql driver registered by pgx/v5/stdlib.
	DriverName = "pgx"

	defaultCheckTimeout = 2 * time.Second
)

// Status describes the current database connectivity state.
type Status struct {
	Configured    bool   `json:"configured"`
	Connected     bool   `json:"connected"`
	Driver        string `json:"driver"`
	Database      string `json:"database,omitempty"`
	ServerVersion string `json:"server_version,omitempty"`
	LatencyMS     int64  `json:"latency_ms,omitempty"`
	Error         string `json:"error,omitempty"`
}

// Client wraps a lazy *sql.DB pool so callers can degrade gracefully when the
// database is unconfigured or temporarily unavailable.
type Client struct {
	db         *sql.DB
	configured bool
	initErr    error
}

// OpenFromEnv initializes a Client using DATABASE_URL from the process
// environment. Leaving DATABASE_URL unset is valid and leaves the client
// unconfigured.
func OpenFromEnv() *Client {
	return Open(strings.TrimSpace(os.Getenv(EnvVar)))
}

// Open creates a lazy database/sql pool for the given PostgreSQL DSN.
// It never dials the network during startup; call Check or DB to connect.
func Open(dsn string) *Client {
	dsn = strings.TrimSpace(dsn)
	if dsn == "" {
		return &Client{configured: false}
	}

	pool, err := sql.Open(DriverName, dsn)
	if err != nil {
		return &Client{
			configured: true,
			initErr:    err,
		}
	}

	pool.SetMaxOpenConns(10)
	pool.SetMaxIdleConns(5)
	pool.SetConnMaxLifetime(30 * time.Minute)
	pool.SetConnMaxIdleTime(5 * time.Minute)

	return &Client{
		db:         pool,
		configured: true,
	}
}

// DB returns the underlying *sql.DB pool, or nil if unconfigured or invalid.
func (c *Client) DB() *sql.DB {
	if c == nil {
		return nil
	}
	return c.db
}

// Close closes the underlying *sql.DB pool if one was opened.
func (c *Client) Close() error {
	if c == nil || c.db == nil {
		return nil
	}
	return c.db.Close()
}

// Check verifies connectivity against PostgreSQL with a bounded timeout.
func (c *Client) Check(ctx context.Context) Status {
	status := Status{Driver: DriverName}
	if c == nil || !c.configured {
		status.Error = EnvVar + " is not set"
		return status
	}
	status.Configured = true

	if c.initErr != nil {
		status.Error = sanitizeError(c.initErr)
		return status
	}
	if c.db == nil {
		status.Error = "database pool is not initialized"
		return status
	}

	checkCtx := ctx
	if _, hasDeadline := ctx.Deadline(); !hasDeadline {
		var cancel context.CancelFunc
		checkCtx, cancel = context.WithTimeout(ctx, defaultCheckTimeout)
		defer cancel()
	}

	start := time.Now()
	var dbName, serverVersion string
	err := c.db.QueryRowContext(
		checkCtx,
		"SELECT current_database(), current_setting('server_version')",
	).Scan(&dbName, &serverVersion)
	if err != nil {
		status.Error = sanitizeError(err)
		return status
	}

	status.Connected = true
	status.Database = dbName
	status.ServerVersion = serverVersion
	status.LatencyMS = time.Since(start).Milliseconds()
	return status
}

var (
	dsnCredentialsRe = regexp.MustCompile(`([a-zA-Z][a-zA-Z0-9+.-]*://[^/\s:@]+):[^@\s/]+@`)
	kvPasswordRe     = regexp.MustCompile(`(?i)(password\s*=\s*)('[^']*'|\S+)`)
)

func sanitizeError(err error) string {
	if err == nil {
		return ""
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return "database connection timed out"
	}
	msg := dsnCredentialsRe.ReplaceAllString(err.Error(), "${1}:***@")
	msg = kvPasswordRe.ReplaceAllString(msg, "${1}***")
	return msg
}
