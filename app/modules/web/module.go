// Package web serves the example PHP pages and Go API.
package web

import (
	"context"
	"net/http"
	"os"

	"github.com/sunnywoon/ghp/app/phpext"
	"github.com/sunnywoon/ghp/framework"
	"github.com/sunnywoon/ghp/framework/db"
	"github.com/sunnywoon/ghp/framework/phpcall"
)

type Module struct{}

func (Module) Name() string { return "web" }

func (Module) Register(app *framework.App) error {
	interval, err := phpExampleInterval()
	if err != nil {
		return err
	}
	pages, err := app.PHPHandler("/index.php")
	if err != nil {
		return err
	}
	phpext.Register()

	dbClient := db.OpenFromEnv()
	if err := app.OnShutdown(dbClient.Close); err != nil {
		return err
	}

	mux := http.NewServeMux()
	apiHandler := newAPIHandler(dbClient)
	mux.Handle("/api", apiHandler)
	mux.Handle("/api/", apiHandler)
	mux.Handle("/", pages)

	addr := os.Getenv("GHP_ADDR")
	if addr == "" {
		addr = "127.0.0.1:8080"
	}
	if err := app.AddHTTP("web", addr, mux); err != nil {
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
