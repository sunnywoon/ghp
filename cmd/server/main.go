package main

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"sync"
	"syscall"
	"time"

	"github.com/dunglas/frankenphp"
	"github.com/sunnywoon/ghp"
	"github.com/sunnywoon/ghp/internal/api"
	"github.com/sunnywoon/ghp/internal/db"
	"github.com/sunnywoon/ghp/internal/phpcall"
	"github.com/sunnywoon/ghp/internal/phpext"
)

func main() {
	if err := run(); err != nil {
		slog.Error("server stopped", "error", err)
		os.Exit(1)
	}
}

func run() error {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	root, cleanup, err := ghp.PHPSourceRoot()
	if err != nil {
		return err
	}
	defer cleanup()

	for _, relative := range []string{"public/index.php", "php/bootstrap.php"} {
		path := filepath.Join(root, relative)
		info, err := os.Stat(path)
		if err != nil {
			return fmt.Errorf("locate PHP sources (check GHP_ROOT in development): %w", err)
		}
		if !info.Mode().IsRegular() {
			return fmt.Errorf("expected a regular PHP source file at %q", path)
		}
	}

	pages, err := frankenphp.NewServer(filepath.Join(root, "public"))
	if err != nil {
		return fmt.Errorf("configure PHP server: %w", err)
	}

	exampleInterval, err := phpExampleInterval()
	if err != nil {
		return err
	}

	addr := os.Getenv("GHP_ADDR")
	if addr == "" {
		addr = "127.0.0.1:8080"
	}
	listener, err := net.Listen("tcp", addr)
	if err != nil {
		return err
	}
	defer listener.Close()

	// Register Go-backed PHP extensions before starting the runtime.
	phpext.Register()
	shutdownPHP, err := phpcall.Init(root, frankenphp.WithServer(pages))
	if err != nil {
		return err
	}
	defer shutdownPHP()

	dbClient := db.OpenFromEnv()
	defer func() {
		if err := dbClient.Close(); err != nil {
			slog.Warn("close database pool failed", "error", err)
		}
	}()

	mux := http.NewServeMux()
	apiHandler := api.NewHandler(dbClient)
	mux.Handle("/api", apiHandler)
	mux.Handle("/api/", apiHandler)
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		// Always execute the front controller and preserve the original URI for PHP routing.
		pageRequest := r.Clone(r.Context())
		pageRequest.URL.Path = "/index.php"
		pageRequest.URL.RawPath = ""
		if err := pages.ServeHTTP(w, pageRequest, frankenphp.WithOriginalRequest(r)); err != nil {
			slog.Error("PHP request failed", "path", r.URL.Path, "error", err)
			http.Error(w, "Internal Server Error", http.StatusInternalServerError)
		}
	})

	server := &http.Server{
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	if exampleInterval > 0 {
		exampleCtx, cancelExample := context.WithCancel(ctx)
		var example sync.WaitGroup
		example.Go(func() { runPHPExample(exampleCtx, exampleInterval, phpcall.Call) })
		defer func() {
			cancelExample()
			example.Wait()
		}()
	}

	slog.Info("HTTP server listening", "address", listener.Addr())
	serveErr := make(chan error, 1)
	go func() {
		serveErr <- server.Serve(listener)
	}()

	select {
	case err := <-serveErr:
		if !errors.Is(err, http.ErrServerClosed) {
			return err
		}
		return nil
	case <-ctx.Done():
		// A second signal can exit immediately if a request stalls shutdown.
		stop()
		return server.Shutdown(context.Background())
	}
}
