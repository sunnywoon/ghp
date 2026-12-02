package main

import (
	"log/slog"
	"os"

	"github.com/sunnywoon/ghp"
	"github.com/sunnywoon/ghp/example"
	"github.com/sunnywoon/ghp/example/app/modules"
)

func main() {
	cfg, err := ghp.LoadConfig("")
	if err != nil {
		slog.Error("load config", "error", err)
		os.Exit(1)
	}
	if err := ghp.Run(
		ghp.WithConfig(cfg),
		ghp.WithSource(example.Source()),
		ghp.WithModules(modules.All()...),
	); err != nil {
		slog.Error("server stopped", "error", err)
		os.Exit(1)
	}
}
