// Package web serves the example PHP pages and Go API.
package web

import (
	"context"
	"net/http"

	"github.com/sunnywoon/ghp"
	"github.com/sunnywoon/ghp/db"
	"github.com/sunnywoon/ghp/example/app/phpext"
	"github.com/sunnywoon/ghp/phpcall"
)

type Module struct{}

func (Module) Name() string { return "web" }

func (Module) Register(app *ghp.App) error {
	interval, err := phpExampleInterval()
	if err != nil {
		return err
	}
	pages, err := app.PHPHandler("/index.php")
	if err != nil {
		return err
	}
	phpext.Register()

	cfg := app.Config()
	dbClient := db.Open(cfg.Database.URL)
	if err := app.OnShutdown(dbClient.Close); err != nil {
		return err
	}

	mux := http.NewServeMux()
	apiHandler := newAPIHandler(dbClient)
	mux.Handle("/api", apiHandler)
	mux.Handle("/api/", apiHandler)
	mux.Handle("/", pages)

	if err := app.AddHTTP("web", cfg.Server.Addr, mux); err != nil {
		return err
	}
	if interval > 0 {
		return app.AddWorker("php-call-example", func(ctx context.Context) error {
			runPHPExample(ctx, interval, phpcall.Call)
			return nil
		})
	}
	return nil
}
