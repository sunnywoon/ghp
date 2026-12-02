// Package ghp provides the lifecycle, configuration, PHP source management,
// and HTTP/worker orchestration for Go and PHP hybrid applications.
package ghp

import (
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"strconv"
	"strings"
	"time"

	"go.yaml.in/yaml/v3"
)

const defaultConfigFile = "ghp.yaml"

// Config holds application runtime settings loaded from YAML and environment
// variables. Routes stay in Go code; this struct covers network addresses,
// timeouts, database DSN, and PHP runtime tuning.
type Config struct {
	Server   ServerConfig   `yaml:"server"`
	Internal InternalConfig `yaml:"internal"`
	Database DatabaseConfig `yaml:"database"`
	PHP      PHPConfig      `yaml:"php"`
}

// ServerConfig configures the primary HTTP listener and graceful shutdown.
type ServerConfig struct {
	Addr              string        `yaml:"addr"`
	ReadHeaderTimeout time.Duration `yaml:"read_header_timeout"`
	ReadTimeout       time.Duration `yaml:"read_timeout"`
	WriteTimeout      time.Duration `yaml:"write_timeout"`
	IdleTimeout       time.Duration `yaml:"idle_timeout"`
	ShutdownTimeout   time.Duration `yaml:"shutdown_timeout"`
}

// InternalConfig configures an optional internal HTTP service (such as /health).
type InternalConfig struct {
	Enabled bool   `yaml:"enabled"`
	Addr    string `yaml:"addr"`
}

// DatabaseConfig holds the PostgreSQL connection string.
type DatabaseConfig struct {
	URL string `yaml:"url"`
}

// PHPConfig configures PHP source discovery and FrankenPHP runtime tuning.
type PHPConfig struct {
	Root        string            `yaml:"root"`
	NumThreads  int               `yaml:"num_threads"`
	MaxThreads  int               `yaml:"max_threads"`
	MaxWaitTime time.Duration     `yaml:"max_wait_time"`
	MaxRequests int               `yaml:"max_requests"`
	INI         map[string]string `yaml:"ini"`
}

// DefaultConfig returns the framework defaults.
func DefaultConfig() Config {
	return Config{
		Server: ServerConfig{
			Addr:              "127.0.0.1:8080",
			ReadHeaderTimeout: 5 * time.Second,
			IdleTimeout:       60 * time.Second,
			ShutdownTimeout:   15 * time.Second,
		},
		Internal: InternalConfig{
			Enabled: false,
			Addr:    "127.0.0.1:8081",
		},
		PHP: PHPConfig{
			Root: ".",
		},
	}
}

// LoadConfig reads a YAML config file and applies environment variable
// overrides.
//
// File selection order:
//  1. GHP_CONFIG environment variable (required to exist when non-empty).
//  2. The path argument (required to exist when non-empty).
//  3. ./ghp.yaml if present; falls back to DefaultConfig() when absent.
//
// Supported environment overrides:
//   - GHP_ADDR
//   - GHP_READ_HEADER_TIMEOUT, GHP_READ_TIMEOUT, GHP_WRITE_TIMEOUT,
//     GHP_IDLE_TIMEOUT, GHP_SHUTDOWN_TIMEOUT
//   - GHP_INTERNAL_ADDR (non-empty enables internal service; empty disables it)
//   - GHP_INTERNAL_ENABLED (true/false)
//   - DATABASE_URL
//   - GHP_ROOT
func LoadConfig(path string) (Config, error) {
	cfg := DefaultConfig()

	selectedPath := strings.TrimSpace(path)
	required := selectedPath != ""
	if envPath := strings.TrimSpace(os.Getenv("GHP_CONFIG")); envPath != "" {
		selectedPath = envPath
		required = true
	} else if selectedPath == "" {
		selectedPath = defaultConfigFile
	}

	if err := loadConfigFile(&cfg, selectedPath, required); err != nil {
		return Config{}, err
	}
	if err := applyEnvOverrides(&cfg); err != nil {
		return Config{}, err
	}
	if err := cfg.normalizeAndValidate(); err != nil {
		return Config{}, err
	}
	return cfg, nil
}

func loadConfigFile(cfg *Config, path string, required bool) error {
	f, err := os.Open(path)
	if err != nil {
		if !required && errors.Is(err, os.ErrNotExist) {
			return nil
		}
		return fmt.Errorf("read config %q: %w", path, err)
	}
	defer f.Close()

	dec := yaml.NewDecoder(f)
	dec.KnownFields(true)
	if err := dec.Decode(cfg); err != nil && !errors.Is(err, io.EOF) {
		return fmt.Errorf("parse config %q: %w", path, err)
	}
	return nil
}

func applyEnvOverrides(cfg *Config) error {
	if addr := strings.TrimSpace(os.Getenv("GHP_ADDR")); addr != "" {
		cfg.Server.Addr = addr
	}

	for _, item := range []struct {
		env      string
		target   *time.Duration
		positive bool
	}{
		{"GHP_READ_HEADER_TIMEOUT", &cfg.Server.ReadHeaderTimeout, false},
		{"GHP_READ_TIMEOUT", &cfg.Server.ReadTimeout, false},
		{"GHP_WRITE_TIMEOUT", &cfg.Server.WriteTimeout, false},
		{"GHP_IDLE_TIMEOUT", &cfg.Server.IdleTimeout, false},
		{"GHP_SHUTDOWN_TIMEOUT", &cfg.Server.ShutdownTimeout, true},
	} {
		raw := strings.TrimSpace(os.Getenv(item.env))
		if raw == "" {
			continue
		}
		d, err := time.ParseDuration(raw)
		if err != nil {
			return fmt.Errorf("invalid %s %q: %w", item.env, raw, err)
		}
		if item.positive && d <= 0 {
			return fmt.Errorf("%s must be positive, got %s", item.env, d)
		}
		if !item.positive && d < 0 {
			return fmt.Errorf("%s must not be negative, got %s", item.env, d)
		}
		*item.target = d
	}

	if raw, ok := os.LookupEnv("GHP_INTERNAL_ADDR"); ok {
		addr := strings.TrimSpace(raw)
		if addr == "" {
			cfg.Internal.Enabled = false
			cfg.Internal.Addr = ""
		} else {
			cfg.Internal.Enabled = true
			cfg.Internal.Addr = addr
		}
	}
	if raw := strings.TrimSpace(os.Getenv("GHP_INTERNAL_ENABLED")); raw != "" {
		enabled, err := strconv.ParseBool(raw)
		if err != nil {
			return fmt.Errorf("invalid GHP_INTERNAL_ENABLED %q: %w", raw, err)
		}
		cfg.Internal.Enabled = enabled
	}

	if raw, ok := os.LookupEnv("DATABASE_URL"); ok {
		cfg.Database.URL = strings.TrimSpace(raw)
	}
	if root := strings.TrimSpace(os.Getenv("GHP_ROOT")); root != "" {
		cfg.PHP.Root = root
	}
	return nil
}

func (c *Config) normalizeAndValidate() error {
	defaults := DefaultConfig()
	if strings.TrimSpace(c.Server.Addr) == "" {
		c.Server.Addr = defaults.Server.Addr
	}
	if c.Server.ReadHeaderTimeout == 0 {
		c.Server.ReadHeaderTimeout = defaults.Server.ReadHeaderTimeout
	}
	if c.Server.IdleTimeout == 0 {
		c.Server.IdleTimeout = defaults.Server.IdleTimeout
	}
	if c.Server.ShutdownTimeout == 0 {
		c.Server.ShutdownTimeout = defaults.Server.ShutdownTimeout
	}
	if strings.TrimSpace(c.PHP.Root) == "" {
		c.PHP.Root = defaults.PHP.Root
	}

	if c.Server.ReadHeaderTimeout < 0 {
		return errors.New("server.read_header_timeout must not be negative")
	}
	if c.Server.ReadTimeout < 0 {
		return errors.New("server.read_timeout must not be negative")
	}
	if c.Server.WriteTimeout < 0 {
		return errors.New("server.write_timeout must not be negative")
	}
	if c.Server.IdleTimeout < 0 {
		return errors.New("server.idle_timeout must not be negative")
	}
	if c.Server.ShutdownTimeout <= 0 {
		return errors.New("server.shutdown_timeout must be positive")
	}
	if c.Internal.Enabled && strings.TrimSpace(c.Internal.Addr) == "" {
		return errors.New("internal.addr is required when internal.enabled is true")
	}
	if c.PHP.NumThreads < 0 {
		return errors.New("php.num_threads must not be negative")
	}
	if c.PHP.MaxThreads < 0 {
		return errors.New("php.max_threads must not be negative")
	}
	if c.PHP.NumThreads > 0 && c.PHP.MaxThreads > 0 && c.PHP.NumThreads > c.PHP.MaxThreads {
		return errors.New("php.num_threads must not exceed php.max_threads")
	}
	if c.PHP.MaxWaitTime < 0 {
		return errors.New("php.max_wait_time must not be negative")
	}
	if c.PHP.MaxRequests < 0 {
		return errors.New("php.max_requests must not be negative")
	}
	return nil
}

func (c Config) clone() Config {
	out := c
	if c.PHP.INI != nil {
		out.PHP.INI = maps.Clone(c.PHP.INI)
	}
	return out
}
