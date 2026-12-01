// Package internalhttp provides an optional HTTP service for internal probes.
package internalhttp

import (
	"net/http"
	"os"

	"github.com/sunnywoon/ghp/framework"
)

type Module struct{}

func (Module) Name() string { return "internal" }

func (Module) Register(app *framework.App) error {
	addr := os.Getenv("GHP_INTERNAL_ADDR")
	if addr == "" {
		return nil
	}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /health", func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte("ok\n"))
	})
	return app.AddHTTP("internal", addr, mux)
}
