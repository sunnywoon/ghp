//go:build !embedphp

package ghp

import (
	"os"
	"path/filepath"
)

// PHPSourceRoot returns the app root and a cleanup function.
func PHPSourceRoot() (string, func(), error) {
	root := os.Getenv("GHP_ROOT")
	if root == "" {
		root = "."
	}

	absolute, err := filepath.Abs(root)
	return absolute, func() {}, err
}
