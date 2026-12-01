package main

import (
	"log/slog"
	"os"

	"github.com/sunnywoon/ghp/app/modules"
	"github.com/sunnywoon/ghp/framework"
)

func main() {
	if err := framework.Run(modules.All()...); err != nil {
		slog.Error("server stopped", "error", err)
		os.Exit(1)
	}
}
