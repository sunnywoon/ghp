//go:build !embedphp

// Package example holds the application's PHP source binding.
package example

import "github.com/sunnywoon/ghp"

// Source loads public/ and php/ from disk during development.
// An empty path uses Config.PHP.Root (or GHP_ROOT / ".").
func Source() ghp.Source {
	return ghp.DiskSource("")
}
