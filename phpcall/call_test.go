package phpcall

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/dunglas/frankenphp"
)

func TestCall(t *testing.T) {
	t.Setenv(tokenEnv, "")
	t.Setenv("PHP_CALL_TEST_PASSWORD", "fixture-environment-value")

	root := t.TempDir()
	// Notice: fixtures do NOT copy php/internal/call.php; phpcall supplies it
	// from the framework's embedded assets.
	writeFixture(t, root, "php/bootstrap.php", `<?php
require __DIR__ . '/fixtures.php';
require_once $_SERVER['GHP_FRAMEWORK_PHP_DIR'] . '/db.php';
class_alias(Vendor\PrivateProbe::class, 'App\PrivateAlias');
spl_autoload_register(static function (string $class): void {
    if ($class === 'App\Probe') {
        require __DIR__ . '/probe.php';
    }
});
return ['name' => 'fixture', 'phpcall_classes' => [Vendor\AllowedProbe::class]];
`)
	writeFixture(t, root, "php/fixtures.php", `<?php
namespace Vendor;
final class AllowedProbe {
    public function run(): bool { return true; }
}
final class PrivateProbe {
    public function run(): bool { return true; }
}
`)
	writeFixture(t, root, "php/probe.php", `<?php
namespace App;
abstract class AbstractProbe {}
final class Probe {
    public function __construct(private array $app) {}
    public function run(array $args): array {
        echo 'incidental output';
        return [$this->app['name'], $args];
    }
    public function noArgs(): bool { return false; }
    public function hasFrameworkDBHelper(): bool { return function_exists('ghp_db_status'); }
    public function business(): never {
        throw new \DomainException('fixture failed password=inline-value; token="quoted value"');
    }
    public function runtime(): never {
        throw new \InvalidArgumentException("runtime error " . getenv('PHP_CALL_TEST_PASSWORD') . "\r\nnext line");
    }
    public function invalidResult(): string { return "\xFF"; }
    public function largeResult(): string { return str_repeat('a', 4 * 1024 * 1024); }
    public function hold(): bool {
        touch(__DIR__ . '/entered');
        for ($i = 0; $i < 500; $i++) {
            if (is_file(__DIR__ . '/release')) {
                return true;
            }
            usleep(10000);
        }
        return false;
    }
    public static function staticMethod(): void {}
    private function privateMethod(): void {}
    public function twoArgs(array $one, array $two): void {}
}
`)
	writeFixture(t, root, "public/probe.php", `<?php echo json_encode(($_SERVER['GHP_PHP_CALL_TOKEN'] ?? '') !== '' || (string) getenv('GHP_PHP_CALL_TOKEN') !== '');`)
	pages, err := frankenphp.NewServer(filepath.Join(root, "public"))
	if err != nil {
		t.Fatal(err)
	}

	logPath := filepath.Join(root, "php-errors.log")
	stop, err := InitContext(root, frankenphp.WithServer(pages), frankenphp.WithNumThreads(2),
		frankenphp.WithPhpIni(map[string]string{"log_errors": "1", "error_log": logPath}))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		writeFixture(t, root, "php/release", "")
		if err := stop(context.Background()); err != nil {
			t.Error(err)
		}
	})

	t.Run("autoload and bootstrap", func(t *testing.T) {
		for _, tc := range []struct {
			class, method string
			args          any
			want          string
		}{
			{`App\Probe`, "run", map[string]int{"foo": 1}, `["fixture",{"foo":1}]`},
			{`\App\Probe`, "run", []string{"daily"}, `["fixture",["daily"]]`},
			{`App\Probe`, "noArgs", nil, "false"},
			{`App\Probe`, "hasFrameworkDBHelper", nil, "true"},
			{`vendor\allowedprobe`, "run", nil, "true"},
		} {
			result, err := Call(t.Context(), tc.class, tc.method, tc.args)
			if err != nil || string(result) != tc.want {
				t.Errorf("%s::%s returned %s / %v, want %s", tc.class, tc.method, result, err, tc.want)
			}
		}
	})

	t.Run("classified errors and redacted logs", func(t *testing.T) {
		for _, tc := range []struct {
			class, method string
			args          any
			code          ErrorCode
			status        int
		}{
			{"EmptyIterator", "valid", nil, CodeProtocol, 400},
			{`Vendor\PrivateProbe`, "run", nil, CodeProtocol, 400},
			{`App\PrivateAlias`, "run", nil, CodeProtocol, 400},
			{`App\Missing`, "run", nil, CodeProtocol, 400},
			{`App\Probe`, "run", "scalar", CodeProtocol, 400},
			{`App\Probe`, "missing", nil, CodeProtocol, 400},
			{`App\Probe`, "__construct", nil, CodeProtocol, 400},
			{`App\Probe`, "privateMethod", nil, CodeProtocol, 400},
			{`App\Probe`, "staticMethod", nil, CodeProtocol, 400},
			{`App\Probe`, "twoArgs", nil, CodeProtocol, 400},
			{`App\Probe`, "business", nil, CodeBusiness, 422},
			{`App\Probe`, "runtime", nil, CodeRuntime, 500},
			{`App\Probe`, "invalidResult", nil, CodeRuntime, 500},
			{`App\Probe`, "largeResult", nil, CodeRuntime, 200},
			{`App\Probe`, "run", []string{strings.Repeat("a", maxRequestBody)}, CodeProtocol, 0},
		} {
			_, err := Call(t.Context(), tc.class, tc.method, tc.args)
			if got, ok := errors.AsType[*CallError](err); !ok || got.Code != tc.code || got.Status != tc.status {
				t.Errorf("%s::%s error = %v, want %s/%d", tc.class, tc.method, err, tc.code, tc.status)
			}
			if err != nil && (strings.Contains(err.Error(), "inline-value") || strings.Contains(err.Error(), "fixture-environment-value")) {
				t.Errorf("sensitive exception text returned to Go: %v", err)
			}
		}
		log, err := os.ReadFile(logPath)
		if err != nil {
			t.Fatal(err)
		}
		for _, want := range []string{"PHP class is not allowed", "PHP class alias resolves outside the allowlist", "(DomainException): fixture failed", "(InvalidArgumentException): runtime error [redacted] next line"} {
			if !strings.Contains(string(log), want) {
				t.Errorf("PHP log lacks %q: %s", want, log)
			}
		}
		for _, secret := range []string{"inline-value", "quoted value", "fixture-environment-value"} {
			if strings.Contains(string(log), secret) {
				t.Error("PHP log contains a fixture secret")
			}
		}
	})

	t.Run("context cancellation and timeout", func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		cancel()
		if _, err := Call(ctx, `App\Probe`, "run", nil); !errors.Is(err, context.Canceled) {
			t.Errorf("error = %v, want context.Canceled", err)
		}
		ctx, cancel = context.WithDeadline(t.Context(), time.Now().Add(-time.Second))
		defer cancel()
		_, err := Call(ctx, `App\Probe`, "run", nil)
		got, ok := errors.AsType[*CallError](err)
		if !ok || got.Code != CodeTimeout || !errors.Is(err, context.DeadlineExceeded) {
			t.Errorf("error = %v, want timeout wrapping context.DeadlineExceeded", err)
		}
	})

	t.Run("entry rejects unauthenticated or malformed requests", func(t *testing.T) {
		runtime := callRuntime.current
		for _, tc := range []struct {
			method, token, body string
			status              int
		}{
			{"POST", "", "", 403},
			{"POST", "invalid", "", 403},
			{"GET", runtime.token, "", 405},
			{"POST", runtime.token, "{", 400},
			{"POST", runtime.token, "123", 400},
			{"POST", runtime.token, strings.Repeat(" ", maxRequestBody+1), 400},
		} {
			req := httptest.NewRequest(tc.method, "http://phpcall.internal"+scriptPath, strings.NewReader(tc.body))
			req.Header.Set(tokenHeader, tc.token)
			rec := httptest.NewRecorder()
			if err := runtime.server.ServeHTTP(rec, req); err != nil {
				t.Fatal(err)
			}
			if rec.Code != tc.status || !strings.Contains(rec.Body.String(), `"code":"protocol"`) {
				t.Errorf("%s received %d %q, want HTTP %d protocol error", tc.method, rec.Code, rec.Body, tc.status)
			}
		}
	})

	t.Run("public document root and environment are isolated", func(t *testing.T) {
		for _, path := range []string{scriptPath, "/php/internal/call.php", "/../php/internal/call.php"} {
			req := httptest.NewRequest(http.MethodPost, "http://public.test"+path, nil)
			req.Header.Set(tokenHeader, callRuntime.current.token)
			rec := httptest.NewRecorder()
			if err := pages.ServeHTTP(rec, req); err != nil {
				t.Fatal(err)
			}
			if rec.Code != http.StatusNotFound {
				t.Errorf("public %s returned %d, want 404", path, rec.Code)
			}
		}
		req := httptest.NewRequest(http.MethodGet, "http://public.test/probe.php", nil)
		rec := httptest.NewRecorder()
		if err := pages.ServeHTTP(rec, req); err != nil {
			t.Fatal(err)
		}
		if rec.Code != http.StatusOK || rec.Body.String() != "false" {
			t.Errorf("public PHP probe returned status %d or detected an internal credential", rec.Code)
		}
	})

	t.Run("shutdown closes admission while a PHP call is running", func(t *testing.T) {
		result := make(chan error, 1)
		go func() {
			_, err := Call(t.Context(), `App\Probe`, "hold", nil)
			result <- err
		}()
		deadline := time.Now().Add(3 * time.Second)
		for {
			if _, err := os.Stat(filepath.Join(root, "php/entered")); err == nil {
				break
			}
			if time.Now().After(deadline) {
				t.Fatal("PHP fixture never entered the blocking method")
			}
			time.Sleep(5 * time.Millisecond)
		}
		if result, err := Call(t.Context(), `App\Probe`, "noArgs", nil); err != nil || string(result) != "false" {
			t.Fatalf("concurrent call returned %s / %v", result, err)
		}
		shutdownCtx, cancel := context.WithTimeout(t.Context(), 50*time.Millisecond)
		defer cancel()
		if err := stop(shutdownCtx); !errors.Is(err, context.DeadlineExceeded) {
			t.Fatalf("shutdown error = %v", err)
		}
		if _, err := Call(t.Context(), `App\Probe`, "noArgs", nil); err == nil {
			t.Error("call was admitted after shutdown started")
		}
		if _, err := Init(root); err == nil {
			t.Error("new runtime started before the old runtime stopped")
		}
		writeFixture(t, root, "php/release", "")
		select {
		case <-result:
		case <-time.After(3 * time.Second):
			t.Fatal("in-flight call did not exit after release")
		}
	})
}

func writeFixture(t *testing.T, root, relative, content string) {
	t.Helper()
	path := filepath.Join(root, relative)
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0600); err != nil {
		t.Fatal(err)
	}
}
