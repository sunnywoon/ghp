//go:build embedphp

package ghp

import (
	"embed"
	"fmt"
	"os"
)

//go:embed public php
var phpSources embed.FS

// PHPSourceRoot extracts both directories so PHP can open scripts by filename.
func PHPSourceRoot() (string, func(), error) {
	root, err := os.MkdirTemp("", "ghp-php-")
	if err != nil {
		return "", nil, fmt.Errorf("create PHP source directory: %w", err)
	}

	cleanup := func() { _ = os.RemoveAll(root) }
	if err := os.CopyFS(root, phpSources); err != nil {
		cleanup()
		return "", nil, fmt.Errorf("extract embedded PHP sources: %w", err)
	}

	return root, cleanup, nil
}
