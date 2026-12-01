package phpcall

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/dunglas/frankenphp"
	"github.com/sunnywoon/ghp"
)

func TestCall(t *testing.T) {
	t.Setenv("DATABASE_URL", "")
	t.Setenv("PHP_DB_DSN", "")
	t.Setenv(tokenEnv, "")

	_, file, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("cannot locate repository root")
	}
	t.Setenv("GHP_ROOT", filepath.Join(filepath.Dir(file), "../.."))
	root, cleanup, err := ghp.PHPSourceRoot()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(cleanup)

	pages, err := frankenphp.NewServer(filepath.Join(root, "public"))
	if err != nil {
		t.Fatal(err)
	}
	probeRoot := t.TempDir()
	probe := `<?php echo json_encode(($_SERVER['GHP_PHP_CALL_TOKEN'] ?? '') !== '' || (string) getenv('GHP_PHP_CALL_TOKEN') !== '');`
	if err := os.WriteFile(filepath.Join(probeRoot, "probe.php"), []byte(probe), 0600); err != nil {
		t.Fatal(err)
	}
	probePages, err := frankenphp.NewServer(probeRoot)
	if err != nil {
		t.Fatal(err)
	}
	stop, err := Init(root, frankenphp.WithServer(pages), frankenphp.WithServer(probePages), frankenphp.WithNumThreads(1))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(stop)

	t.Run("autoload and bootstrap app", func(t *testing.T) {
		result, err := Call(t.Context(), `App\Example\Report`, "run", map[string]any{"foo": 1})
		if err != nil {
			t.Fatal(err)
		}
		var report struct {
			App        string
			Args       map[string]int
			Configured bool
			Connected  bool
			Status     string
		}
		if err := json.Unmarshal(result, &report); err != nil {
			t.Fatal(err)
		}
		if report.App != "ghp" || report.Args["foo"] != 1 || report.Configured || report.Connected || report.Status != "database not configured" {
			t.Errorf("report = %+v", report)
		}
	})

	t.Run("positional PHP array", func(t *testing.T) {
		result, err := Call(t.Context(), `App\Example\Report`, "run", []string{"daily"})
		if err != nil {
			t.Fatal(err)
		}
		var report struct{ Args []string }
		if err := json.Unmarshal(result, &report); err != nil {
			t.Fatal(err)
		}
		if len(report.Args) != 1 || report.Args[0] != "daily" {
			t.Errorf("args = %v", report.Args)
		}
	})

	t.Run("no constructor or method arguments", func(t *testing.T) {
		result, err := Call(t.Context(), "EmptyIterator", "valid", nil)
		if err != nil || string(result) != "false" {
			t.Fatalf("result = %s, error = %v", result, err)
		}
	})

	t.Run("missing class and invalid arguments", func(t *testing.T) {
		if _, err := Call(t.Context(), `App\Example\Missing`, "run", nil); err == nil {
			t.Error("missing class returned no error")
		}
		if _, err := Call(t.Context(), `App\Example\Report`, "run", "not an array"); err == nil {
			t.Error("scalar argument returned no error")
		}
	})

	t.Run("cancelled context", func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		cancel()
		_, err := Call(ctx, `App\Example\Report`, "run", nil)
		if !errors.Is(err, context.Canceled) {
			t.Errorf("error = %v, want context.Canceled", err)
		}
	})

	t.Run("missing or incorrect token returns 403", func(t *testing.T) {
		for _, provided := range []string{"", "invalid"} {
			req := httptest.NewRequest(http.MethodPost, "http://phpcall.internal"+scriptPath, nil)
			if provided != "" {
				req.Header.Set(tokenHeader, provided)
			}
			rec := httptest.NewRecorder()
			if err := callRuntime.server.ServeHTTP(rec, req); err != nil {
				t.Fatal(err)
			}
			if rec.Code != http.StatusForbidden || rec.Body.String() != `{"error":"forbidden"}` {
				t.Errorf("status = %d, want 403 with forbidden JSON", rec.Code)
			}
		}
	})

	t.Run("public document root cannot execute the entry", func(t *testing.T) {
		for _, path := range []string{scriptPath, "/php/internal/call.php", "/../php/internal/call.php"} {
			req := httptest.NewRequest(http.MethodPost, "http://public.test"+path, strings.NewReader(`{"class":"EmptyIterator","method":"valid"}`))
			req.Header.Set(tokenHeader, callRuntime.token)
			rec := httptest.NewRecorder()
			if err := pages.ServeHTTP(rec, req); err != nil {
				t.Fatal(err)
			}
			if rec.Code != http.StatusNotFound {
				t.Errorf("public %s returned %d, want 404", path, rec.Code)
			}
		}
	})

	t.Run("public PHP environment has no internal token", func(t *testing.T) {
		req := httptest.NewRequest(http.MethodGet, "http://public.test/probe.php", nil)
		rec := httptest.NewRecorder()
		if err := probePages.ServeHTTP(rec, req); err != nil {
			t.Fatal(err)
		}
		if rec.Code != http.StatusOK || rec.Body.String() != "false" {
			t.Errorf("public PHP probe returned status %d or detected an internal credential", rec.Code)
		}
	})
}
