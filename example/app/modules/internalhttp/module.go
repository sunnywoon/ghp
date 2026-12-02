// Package internalhttp provides an optional HTTP service for internal probes.
package internalhttp

import (
	"net/http"

	"github.com/sunnywoon/ghp"
)

type Module struct{}

func (Module) Name() string { return "internal" }

func (Module) Register(app *ghp.App) error {
	cfg := app.Config().Internal
	if !cfg.Enabled {
		return nil
	}
	mux := http.NewServeMux()
	mux.HandleFunc("GET /health", func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte("ok\n"))
	})
	return app.AddHTTP("internal", cfg.Addr, mux)
}
