package phpext_test

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"testing"

	"github.com/dunglas/frankenphp"
	"github.com/sunnywoon/ghp/example/app/phpext"
)

func TestExtensionFunctions(t *testing.T) {
	dir := t.TempDir()
	script := `<?php
declare(strict_types=1);
echo json_encode([
    'loaded' => extension_loaded('ghp'),
    'version' => ghp_version(),
    'hello_default' => ghp_hello(),
    'hello_null' => ghp_hello(null),
    'hello_blank' => ghp_hello('   '),
    'hello_named' => ghp_hello('FrankenPHP'),
]);
`
	if err := os.WriteFile(filepath.Join(dir, "index.php"), []byte(script), 0o600); err != nil {
		t.Fatalf("write test script: %v", err)
	}

	pages, err := frankenphp.NewServer(dir)
	if err != nil {
		t.Fatalf("NewServer: %v", err)
	}

	phpext.Register()
	if err := frankenphp.Init(frankenphp.WithServer(pages), frankenphp.WithNumThreads(1)); err != nil {
		t.Fatalf("frankenphp.Init: %v", err)
	}
	defer frankenphp.Shutdown()

	req := httptest.NewRequest(http.MethodGet, "http://example.com/index.php", nil)
	rec := httptest.NewRecorder()
	if err := pages.ServeHTTP(rec, req); err != nil {
		t.Fatalf("ServeHTTP: %v", err)
	}

	var got struct {
		Loaded       bool   `json:"loaded"`
		Version      string `json:"version"`
		HelloDefault string `json:"hello_default"`
		HelloNull    string `json:"hello_null"`
		HelloBlank   string `json:"hello_blank"`
		HelloNamed   string `json:"hello_named"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatalf("unmarshal response %q: %v", rec.Body.String(), err)
	}

	if !got.Loaded {
		t.Errorf("expected extension_loaded('ghp') to be true")
	}
	wantVersion := "ghp/" + phpext.Version + " (" + runtime.Version() + ")"
	if got.Version != wantVersion {
		t.Errorf("ghp_version() = %q, want %q", got.Version, wantVersion)
	}
	if got.HelloDefault != "Hello, world, from Go extension!" {
		t.Errorf("ghp_hello() = %q", got.HelloDefault)
	}
	if got.HelloNull != "Hello, world, from Go extension!" {
		t.Errorf("ghp_hello(null) = %q", got.HelloNull)
	}
	if got.HelloBlank != "Hello, world, from Go extension!" {
		t.Errorf("ghp_hello('   ') = %q", got.HelloBlank)
	}
	if got.HelloNamed != "Hello, FrankenPHP, from Go extension!" {
		t.Errorf("ghp_hello('FrankenPHP') = %q", got.HelloNamed)
	}
}
