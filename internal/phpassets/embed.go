// Package phpassets holds the framework-owned PHP runtime scripts embedded in
// the ghp Go module.
package phpassets

import (
	_ "embed"
	"fmt"
	"os"
	"path/filepath"
)

// FrameworkDirEnv is the server environment variable pointing PHP code to the
// framework's helper directory (containing db.php).
const FrameworkDirEnv = "GHP_FRAMEWORK_PHP_DIR"

//go:embed call.php
var callScript []byte

//go:embed db.php
var dbScript []byte

// MaterializeHelpers writes the framework's PHP helper scripts into dir.
func MaterializeHelpers(dir string) error {
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return fmt.Errorf("create framework PHP helper directory: %w", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "db.php"), dbScript, 0o600); err != nil {
		return fmt.Errorf("write framework db.php: %w", err)
	}
	return nil
}

// MaterializeCallDir writes the private phpcall entry point and framework
// helpers into dir.
func MaterializeCallDir(dir string) error {
	if err := MaterializeHelpers(dir); err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(dir, "call.php"), callScript, 0o600); err != nil {
		return fmt.Errorf("write framework call.php: %w", err)
	}
	return nil
}
