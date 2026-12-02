package ghp

import (
	"errors"
	"fmt"
	"io/fs"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"strings"

	"github.com/dunglas/frankenphp"
	"github.com/sunnywoon/ghp/internal/phpassets"
	"github.com/sunnywoon/ghp/phpcall"
)

// PHPHandler registers a handler that executes a fixed script in public/ and
// preserves the original request URI for application routing.
func (a *App) PHPHandler(script string) (http.Handler, error) {
	file, absolute := strings.CutPrefix(script, "/")
	if !absolute || !fs.ValidPath(file) || !strings.HasSuffix(file, ".php") {
		return nil, fmt.Errorf("invalid public PHP script path %q", script)
	}
	if err := requirePHPFile(a.root, filepath.Join("public", file)); err != nil {
		return nil, err
	}

	if a.pages == nil {
		var serverOpts []frankenphp.ServerOption
		if a.helperDir != "" {
			serverOpts = append(serverOpts, frankenphp.WithServerEnv(map[string]string{
				phpassets.FrameworkDirEnv: a.helperDir,
			}))
		}
		pages, err := frankenphp.NewServer(filepath.Join(a.root, "public"), serverOpts...)
		if err != nil {
			return nil, fmt.Errorf("configure PHP server: %w", err)
		}
		a.pages = pages
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		pageRequest := r.Clone(r.Context())
		for name := range pageRequest.Header {
			if strings.ContainsAny(name, "_.") {
				delete(pageRequest.Header, name)
			}
		}
		pageRequest.URL.Path = script
		pageRequest.URL.RawPath = ""
		if err := phpcall.ServeHTTP(a.pages, w, pageRequest, frankenphp.WithOriginalRequest(r)); err != nil {
			// FrankenPHP sends the rejection response before returning this error.
			if _, rejected := errors.AsType[frankenphp.ErrRejected](err); rejected {
				return
			}
			if r.Context().Err() != nil {
				return
			}
			slog.Error("PHP request failed", "path", r.URL.Path, "error", err)
			http.Error(w, "Internal Server Error", http.StatusInternalServerError)
		}
	}), nil
}

func requirePHPFile(root, relative string) error {
	path := filepath.Join(root, relative)
	info, err := os.Stat(path)
	if err != nil {
		return fmt.Errorf("locate PHP sources (check php.root or GHP_ROOT in development): %w", err)
	}
	if !info.Mode().IsRegular() {
		return fmt.Errorf("expected a regular PHP source file at %q", path)
	}
	return nil
}
