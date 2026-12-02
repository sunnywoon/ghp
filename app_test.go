package ghp

import (
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"
	"testing/fstest"
	"time"

	"github.com/dunglas/frankenphp"
	"github.com/sunnywoon/ghp/phpcall"
)

type testModule struct {
	name     string
	register func(*App) error
}

func (m testModule) Name() string            { return m.name }
func (m testModule) Register(app *App) error { return m.register(app) }

func TestRunContextServesModulesAndDrains(t *testing.T) {
	root := fixtureAppDir(t)

	// Reserve both ephemeral ports at once to avoid reusing the first one.
	webListener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = webListener.Close() })
	internalListener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = internalListener.Close() })
	webAddr, internalAddr := webListener.Addr().String(), internalListener.Addr().String()
	webListener.Close()
	internalListener.Close()

	requestStarted := make(chan struct{})
	releaseRequest := make(chan struct{})
	finishRequest := sync.OnceFunc(func() { close(releaseRequest) })
	workerStarted := make(chan struct{})
	workerCanceled := make(chan struct{})
	releaseWorker := make(chan struct{})
	finishWorker := sync.OnceFunc(func() { close(releaseWorker) })
	workerResult := make(chan error, 1)
	var registered []string
	var cleaned []string

	web := testModule{"web", func(app *App) error {
		registered = append(registered, "web")
		if err := app.OnShutdown(func() error {
			cleaned = append(cleaned, "web")
			return nil
		}); err != nil {
			return err
		}
		mux := http.NewServeMux()
		mux.HandleFunc("GET /web", func(w http.ResponseWriter, _ *http.Request) {
			io.WriteString(w, "web")
		})
		mux.HandleFunc("GET /hold", func(w http.ResponseWriter, _ *http.Request) {
			close(requestStarted)
			<-releaseRequest
			io.WriteString(w, "completed")
		})
		return app.AddHTTP("web", webAddr, mux)
	}}
	internal := testModule{"internal", func(app *App) error {
		registered = append(registered, "internal")
		if err := app.OnShutdown(func() error {
			cleaned = append(cleaned, "internal")
			return nil
		}); err != nil {
			return err
		}
		mux := http.NewServeMux()
		mux.HandleFunc("GET /health", func(w http.ResponseWriter, _ *http.Request) {
			io.WriteString(w, "internal")
		})
		if err := app.AddHTTP("internal", internalAddr, mux); err != nil {
			return err
		}
		return app.AddWorker("hold-php", func(ctx context.Context) error {
			close(workerStarted)
			<-ctx.Done()
			close(workerCanceled)
			<-releaseWorker
			// PHP must still be available while registered workers drain.
			_, err := phpcall.Call(context.Background(), `App\Probe`, "run", nil)
			workerResult <- err
			return err
		})
	}}

	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan struct{})
	var runErr error
	go func() {
		defer close(done)
		runErr = RunContext(ctx, WithSource(DiskSource(root)), WithModules(web, internal))
	}()
	t.Cleanup(func() {
		cancel()
		finishRequest()
		finishWorker()
		waitFor(t, done)
	})
	select {
	case <-workerStarted:
	case <-done:
		t.Fatalf("app stopped at startup: %v", runErr)
	case <-time.After(10 * time.Second):
		t.Fatal("timed out waiting for app startup")
	}
	if !slices.Equal(registered, []string{"web", "internal"}) {
		t.Fatalf("module registration order = %v", registered)
	}

	client := &http.Client{Timeout: 10 * time.Second}
	defer client.CloseIdleConnections()
	for _, check := range []struct {
		addr, path, body string
		status           int
	}{
		{webAddr, "/web", "web", http.StatusOK},
		{internalAddr, "/health", "internal", http.StatusOK},
		{webAddr, "/health", "404 page not found\n", http.StatusNotFound},
		{internalAddr, "/web", "404 page not found\n", http.StatusNotFound},
	} {
		resp, err := client.Get("http://" + check.addr + check.path)
		if err != nil {
			t.Fatal(err)
		}
		body, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		if err != nil || resp.StatusCode != check.status || string(body) != check.body {
			t.Fatalf("GET %s%s: status %d, body %q, error %v", check.addr, check.path, resp.StatusCode, body, err)
		}
	}

	held := make(chan error, 1)
	go func() {
		resp, err := client.Get("http://" + webAddr + "/hold")
		if err == nil {
			_, err = io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
			if resp.StatusCode != http.StatusOK {
				err = errors.New(resp.Status)
			}
		}
		held <- err
	}()
	waitFor(t, requestStarted)
	cancel()
	waitFor(t, workerCanceled)

	for _, addr := range []string{webAddr, internalAddr} {
		deadline := time.Now().Add(5 * time.Second)
		for {
			conn, err := net.DialTimeout("tcp", addr, 100*time.Millisecond)
			if err != nil {
				break
			}
			conn.Close()
			if time.Now().After(deadline) {
				t.Fatalf("listener %s is still open", addr)
			}
			time.Sleep(10 * time.Millisecond)
		}
	}

	finishWorker()
	if err := waitFor(t, workerResult); err != nil {
		t.Fatalf("PHP stopped before worker finished: %v", err)
	}
	select {
	case <-done:
		t.Fatal("app exited before the in-flight HTTP request finished")
	default:
	}
	finishRequest()
	if err := waitFor(t, held); err != nil {
		t.Fatalf("in-flight request failed during shutdown: %v", err)
	}
	waitFor(t, done)
	if runErr != nil {
		t.Fatal(runErr)
	}
	if !slices.Equal(cleaned, []string{"internal", "web"}) {
		t.Errorf("module cleanup order = %v", cleaned)
	}
	if _, err := phpcall.Call(t.Context(), `App\Probe`, "run", nil); err == nil {
		t.Error("PHP still accepts calls after shutdown")
	}
}

func TestRunContextWithEmbedSourceAndFrameworkHelpers(t *testing.T) {
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := listener.Addr().String()
	listener.Close()

	appFS := fstest.MapFS{
		"php/bootstrap.php": {Data: []byte(`<?php
namespace App;
require_once ($_SERVER['GHP_FRAMEWORK_PHP_DIR'] ?? __DIR__ . '/internal') . '/db.php';
final class Probe {
    public function run(): bool { return \function_exists('ghp_db_status'); }
}
return ['db_loaded' => \function_exists('ghp_db_status')];
`)},
		"public/index.php": {Data: []byte(`<?php
$app = require dirname(__DIR__) . '/php/bootstrap.php';
echo $app['db_loaded'] ? 'embed-ok' : 'embed-missing';
`)},
	}

	tmpDir := t.TempDir()
	t.Setenv("TMPDIR", tmpDir)

	ready := make(chan struct{})
	mod := testModule{"embed", func(app *App) error {
		pages, err := app.PHPHandler("/index.php")
		if err != nil {
			return err
		}
		if err := app.AddHTTP("web", addr, pages); err != nil {
			return err
		}
		return app.AddWorker("ready", func(ctx context.Context) error {
			close(ready)
			<-ctx.Done()
			return nil
		})
	}}

	ctx, cancel := context.WithCancel(t.Context())
	done := make(chan error, 1)
	finished := make(chan struct{})
	go func() {
		defer close(finished)
		cfg := DefaultConfig()
		cfg.PHP.NumThreads = 1
		done <- RunContext(ctx, WithConfig(cfg), WithSource(EmbedSource(appFS)), WithModules(mod))
	}()
	t.Cleanup(func() {
		cancel()
		waitFor(t, finished)
	})
	waitFor(t, ready)

	resp, err := http.Get("http://" + addr + "/")
	if err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(resp.Body)
	resp.Body.Close()
	if err != nil || resp.StatusCode != http.StatusOK || string(body) != "embed-ok" {
		t.Fatalf("GET /: status %d body %q err %v", resp.StatusCode, body, err)
	}

	result, err := phpcall.Call(t.Context(), `App\Probe`, "run", nil)
	if err != nil || string(result) != "true" {
		t.Fatalf("phpcall EmbedSource returned %s / %v", result, err)
	}

	cancel()
	if err := waitFor(t, done); err != nil {
		t.Fatalf("RunContext returned %v", err)
	}

	entries, err := os.ReadDir(tmpDir)
	if err != nil {
		t.Fatal(err)
	}
	if len(entries) != 0 {
		t.Fatalf("extracted temp directories were not cleaned up: %v", entries)
	}
}

func TestRunContextRegistrationFailure(t *testing.T) {
	root := fixtureAppDir(t)
	cause := errors.New("registration failed")
	cleaned := false
	err := RunContext(t.Context(), WithSource(DiskSource(root)), WithModules(testModule{"failing", func(app *App) error {
		if err := app.OnShutdown(func() error {
			cleaned = true
			return nil
		}); err != nil {
			return err
		}
		return cause
	}}))
	if !errors.Is(err, cause) || !strings.Contains(err.Error(), "failing") {
		t.Fatalf("registration error = %v", err)
	}
	if !cleaned {
		t.Error("cleanup was skipped after failed registration")
	}
}

func TestModuleValidation(t *testing.T) {
	root := fixtureAppDir(t)
	neverRegister := func(*App) error {
		t.Fatal("registered a module before validating the list")
		return nil
	}
	same := testModule{"same", neverRegister}
	for _, tc := range []struct {
		name    string
		modules []Module
	}{
		{"nil", []Module{nil}},
		{"typed nil", []Module{(*testModule)(nil)}},
		{"blank name", []Module{testModule{" ", neverRegister}}},
		{"duplicate name", []Module{same, same}},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if err := RunContext(t.Context(), WithSource(DiskSource(root)), WithModules(tc.modules...)); err == nil {
				t.Fatal("invalid modules accepted")
			}
		})
	}
	err := RunContext(t.Context(), WithSource(DiskSource(root)), WithModules(testModule{"nil cleanup", func(app *App) error {
		return app.OnShutdown(nil)
	}}))
	if err == nil || !strings.Contains(err.Error(), "shutdown callback") {
		t.Fatalf("nil cleanup registration error = %v", err)
	}
}

func TestWorkerPanicAndShutdownError(t *testing.T) {
	root := fixtureAppDir(t)
	lateErr := errors.New("worker failed during shutdown")
	err := RunContext(t.Context(), WithSource(DiskSource(root)), WithModules(testModule{"workers", func(app *App) error {
		app.ConfigurePHP(frankenphp.WithNumThreads(1))
		if err := app.AddWorker("late failure", func(ctx context.Context) error {
			<-ctx.Done()
			return lateErr
		}); err != nil {
			return err
		}
		return app.AddWorker("panicking", func(context.Context) error {
			panic("fixture panic")
		})
	}}))
	if !errors.Is(err, lateErr) || !strings.Contains(err.Error(), `worker "panicking": panic: fixture panic`) {
		t.Fatalf("app returned %v", err)
	}
}

func TestShutdownDeadline(t *testing.T) {
	root := fixtureAppDir(t)
	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	addr := listener.Addr().String()
	listener.Close()

	workerStarted := make(chan struct{})
	requestStarted := make(chan struct{})
	release := make(chan struct{})
	defer close(release)
	var cleaned bool
	module := testModule{"timeout", func(app *App) error {
		app.ConfigurePHP(frankenphp.WithNumThreads(1))
		if err := app.SetShutdownTimeout(100 * time.Millisecond); err != nil {
			return err
		}
		if err := app.OnShutdown(func() error {
			cleaned = true
			return nil
		}); err != nil {
			return err
		}
		if err := app.AddWorker("blocked", func(context.Context) error {
			close(workerStarted)
			<-release
			return nil
		}); err != nil {
			return err
		}
		return app.AddHTTP("blocked", addr, http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
			close(requestStarted)
			<-release
		}))
	}}

	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	result := make(chan error, 1)
	go func() { result <- RunContext(ctx, WithSource(DiskSource(root)), WithModules(module)) }()
	waitFor(t, workerStarted)
	httpResult := make(chan error, 1)
	client := &http.Client{Timeout: 3 * time.Second}
	defer client.CloseIdleConnections()
	go func() {
		resp, err := client.Get("http://" + addr)
		if resp != nil {
			resp.Body.Close()
		}
		httpResult <- err
	}()
	waitFor(t, requestStarted)
	cancel()
	if err := waitFor(t, result); !errors.Is(err, context.DeadlineExceeded) {
		t.Fatalf("shutdown error = %v", err)
	}
	if !cleaned {
		t.Error("resource cleanup was skipped after the deadline")
	}
	if err := waitFor(t, httpResult); err == nil {
		t.Error("in-flight HTTP connection stayed open")
	}
	if conn, err := net.DialTimeout("tcp", addr, time.Second); err == nil {
		conn.Close()
		t.Error("listener stayed open")
	}
	stop, err := phpcall.Init(root, frankenphp.WithNumThreads(1))
	if err != nil {
		t.Fatalf("idle PHP runtime did not shut down: %v", err)
	}
	stop()
}

func TestPHPHandlerFiltersHeadersAndPreservesRejection(t *testing.T) {
	root := fixtureAppDir(t)
	writeFixture(t, root, "public/index.php", `<?php
echo ($_SERVER['HTTP_X_PROBE'] ?? 'unset') . '|' . $_SERVER['REQUEST_URI'];
`)
	app := &App{root: root}
	handler, err := app.PHPHandler("/index.php")
	if err != nil {
		t.Fatal(err)
	}
	stop, err := phpcall.Init(root, frankenphp.WithServer(app.pages), frankenphp.WithNumThreads(1))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(stop)

	for _, header := range []string{"X-Probe", "X_Probe", "X.Probe"} {
		req := httptest.NewRequest("GET", "/original?q=1", nil)
		req.Header.Set(header, "value")
		rec := httptest.NewRecorder()
		handler.ServeHTTP(rec, req)
		want := "unset|/original?q=1"
		if header == "X-Probe" {
			want = "value|/original?q=1"
		}
		if rec.Code != http.StatusOK || rec.Body.String() != want || req.Header.Get(header) != "value" {
			t.Errorf("%s produced HTTP %d %q", header, rec.Code, rec.Body)
		}
	}

	req := httptest.NewRequest("POST", "/", nil)
	req.Header.Set("Content-Length", "invalid")
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusBadRequest || strings.Contains(rec.Body.String(), "Internal Server Error") {
		t.Errorf("rejected request returned HTTP %d %q", rec.Code, rec.Body)
	}
}

func fixtureAppDir(t *testing.T) string {
	t.Helper()
	root := t.TempDir()
	writeFixture(t, root, "php/bootstrap.php", `<?php
namespace App;
final class Probe {
    public function run(): bool { return true; }
}
return [];
`)
	return root
}

func writeFixture(t *testing.T, root, relative, content string) {
	t.Helper()
	path := filepath.Join(root, relative)
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
}

func waitFor[T any](t *testing.T, ch <-chan T) T {
	t.Helper()
	select {
	case value := <-ch:
		return value
	case <-time.After(10 * time.Second):
		t.Fatal("timed out waiting for app lifecycle event")
		var zero T
		return zero
	}
}
