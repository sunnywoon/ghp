package ghp

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func clearConfigEnv(t *testing.T) {
	t.Helper()
	for _, key := range []string{
		"GHP_CONFIG",
		"GHP_ADDR",
		"GHP_READ_HEADER_TIMEOUT",
		"GHP_READ_TIMEOUT",
		"GHP_WRITE_TIMEOUT",
		"GHP_IDLE_TIMEOUT",
		"GHP_SHUTDOWN_TIMEOUT",
		"GHP_INTERNAL_ADDR",
		"GHP_INTERNAL_ENABLED",
		"DATABASE_URL",
		"GHP_ROOT",
	} {
		t.Setenv(key, "")
		_ = os.Unsetenv(key)
	}
}

func TestLoadConfigDefaultsWhenDefaultFileMissing(t *testing.T) {
	clearConfigEnv(t)
	t.Chdir(t.TempDir())

	cfg, err := LoadConfig("")
	if err != nil {
		t.Fatalf("LoadConfig: %v", err)
	}
	want := DefaultConfig()
	if cfg.Server != want.Server || cfg.Internal != want.Internal || cfg.Database != want.Database || cfg.PHP.Root != want.PHP.Root {
		t.Fatalf("got %+v, want %+v", cfg, want)
	}
}

func TestLoadConfigMissingExplicitPathFails(t *testing.T) {
	clearConfigEnv(t)
	if _, err := LoadConfig(filepath.Join(t.TempDir(), "missing.yaml")); err == nil {
		t.Fatal("expected error for missing explicit config file")
	}

	t.Setenv("GHP_CONFIG", filepath.Join(t.TempDir(), "missing-env.yaml"))
	if _, err := LoadConfig(""); err == nil {
		t.Fatal("expected error for missing GHP_CONFIG file")
	}
}

func TestLoadConfigYAMLAndEnvOverrides(t *testing.T) {
	clearConfigEnv(t)
	dir := t.TempDir()
	path := filepath.Join(dir, "ghp.yaml")
	err := os.WriteFile(path, []byte(`
server:
  addr: 127.0.0.1:9000
  read_header_timeout: 3s
  read_timeout: 10s
  write_timeout: 20s
  idle_timeout: 30s
  shutdown_timeout: 8s
internal:
  enabled: true
  addr: 127.0.0.1:9001
database:
  url: postgres://yaml@127.0.0.1:5432/yaml
php:
  root: ./custom
  num_threads: 2
  max_threads: 4
  max_wait_time: 2s
  max_requests: 500
  ini:
    display_errors: "0"
`), 0o600)
	if err != nil {
		t.Fatal(err)
	}

	cfg, err := LoadConfig(path)
	if err != nil {
		t.Fatalf("LoadConfig: %v", err)
	}
	if cfg.Server.Addr != "127.0.0.1:9000" || cfg.Server.ShutdownTimeout != 8*time.Second ||
		cfg.Server.ReadHeaderTimeout != 3*time.Second || cfg.Server.ReadTimeout != 10*time.Second ||
		cfg.Server.WriteTimeout != 20*time.Second || cfg.Server.IdleTimeout != 30*time.Second {
		t.Fatalf("unexpected server config: %+v", cfg.Server)
	}
	if !cfg.Internal.Enabled || cfg.Internal.Addr != "127.0.0.1:9001" {
		t.Fatalf("unexpected internal config: %+v", cfg.Internal)
	}
	if cfg.Database.URL != "postgres://yaml@127.0.0.1:5432/yaml" {
		t.Fatalf("unexpected database config: %+v", cfg.Database)
	}
	if cfg.PHP.Root != "./custom" || cfg.PHP.NumThreads != 2 || cfg.PHP.MaxThreads != 4 ||
		cfg.PHP.MaxWaitTime != 2*time.Second || cfg.PHP.MaxRequests != 500 || cfg.PHP.INI["display_errors"] != "0" {
		t.Fatalf("unexpected php config: %+v", cfg.PHP)
	}

	// Env vars must override YAML values.
	t.Setenv("GHP_ADDR", ":8080")
	t.Setenv("GHP_SHUTDOWN_TIMEOUT", "25s")
	t.Setenv("GHP_INTERNAL_ADDR", "") // empty disables internal even if YAML enabled it
	t.Setenv("DATABASE_URL", "postgres://env@db:5432/env")
	t.Setenv("GHP_ROOT", "/srv/app")

	cfg, err = LoadConfig(path)
	if err != nil {
		t.Fatalf("LoadConfig with env: %v", err)
	}
	if cfg.Server.Addr != ":8080" || cfg.Server.ShutdownTimeout != 25*time.Second {
		t.Fatalf("env override failed for server: %+v", cfg.Server)
	}
	if cfg.Internal.Enabled || cfg.Internal.Addr != "" {
		t.Fatalf("empty GHP_INTERNAL_ADDR should disable internal: %+v", cfg.Internal)
	}
	if cfg.Database.URL != "postgres://env@db:5432/env" {
		t.Fatalf("env override failed for DATABASE_URL: %+v", cfg.Database)
	}
	if cfg.PHP.Root != "/srv/app" {
		t.Fatalf("env override failed for GHP_ROOT: %+v", cfg.PHP)
	}

	// Non-empty GHP_INTERNAL_ADDR enables internal even when YAML had it disabled.
	t.Setenv("GHP_INTERNAL_ADDR", ":8081")
	cfg, err = LoadConfig(path)
	if err != nil {
		t.Fatalf("LoadConfig with GHP_INTERNAL_ADDR: %v", err)
	}
	if !cfg.Internal.Enabled || cfg.Internal.Addr != ":8081" {
		t.Fatalf("non-empty GHP_INTERNAL_ADDR should enable internal: %+v", cfg.Internal)
	}

	// Explicit GHP_INTERNAL_ENABLED=false overrides even when addr is set.
	t.Setenv("GHP_INTERNAL_ENABLED", "false")
	cfg, err = LoadConfig(path)
	if err != nil {
		t.Fatalf("LoadConfig with GHP_INTERNAL_ENABLED=false: %v", err)
	}
	if cfg.Internal.Enabled {
		t.Fatalf("GHP_INTERNAL_ENABLED=false should disable internal: %+v", cfg.Internal)
	}
}

func TestLoadConfigRejectsUnknownFieldsAndInvalidValues(t *testing.T) {
	clearConfigEnv(t)
	dir := t.TempDir()

	unknownPath := filepath.Join(dir, "unknown.yaml")
	if err := os.WriteFile(unknownPath, []byte("servr:\n  addr: :8080\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := LoadConfig(unknownPath); err == nil {
		t.Fatal("expected error for unknown YAML field")
	}

	badThreads := filepath.Join(dir, "threads.yaml")
	if err := os.WriteFile(badThreads, []byte("php:\n  num_threads: 8\n  max_threads: 4\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := LoadConfig(badThreads); err == nil || !strings.Contains(err.Error(), "num_threads") {
		t.Fatalf("expected thread validation error, got %v", err)
	}

	t.Setenv("GHP_SHUTDOWN_TIMEOUT", "-1s")
	if _, err := LoadConfig(""); err == nil {
		t.Fatal("expected error for negative GHP_SHUTDOWN_TIMEOUT")
	}
}
