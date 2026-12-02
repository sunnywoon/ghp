//go:build embedphp

// Package example holds the application's PHP source binding.
package example

import (
	"embed"

	"github.com/sunnywoon/ghp"
)

//go:embed public php
var phpSources embed.FS

// Source embeds the application's public/ and php/ directories into the binary.
// Framework internal PHP scripts (php/internal/) are supplied automatically by ghp.
func Source() ghp.Source {
	return ghp.EmbedSource(phpSources)
}
