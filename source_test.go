package ghp

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/fstest"
)

func TestPrepareDiskSourceAndReservedInternalPath(t *testing.T) {
	dir := t.TempDir()
	writeFixture(t, dir, "php/bootstrap.php", "<?php return [];\n")

	prepared, err := prepareSource(DiskSource(dir), ".")
	if err != nil {
		t.Fatalf("prepareSource(DiskSource): %v", err)
	}
	if prepared.appRoot != dir {
		t.Fatalf("appRoot = %q, want %q", prepared.appRoot, dir)
	}
	if _, err := os.Stat(filepath.Join(prepared.helperDir, "db.php")); err != nil {
		t.Fatalf("framework db.php not materialized: %v", err)
	}
	prepared.cleanup()
	if _, err := os.Stat(prepared.helperDir); !os.IsNotExist(err) {
		t.Fatalf("helperDir was not cleaned up: %v", err)
	}

	// Business sources must not supply php/internal.
	writeFixture(t, dir, "php/internal/call.php", "<?php // rogue override\n")
	if _, err := prepareSource(DiskSource(dir), "."); err == nil || !strings.Contains(err.Error(), "php/internal") {
		t.Fatalf("expected php/internal rejection in disk mode, got %v", err)
	}
}

func TestPrepareEmbedSourceAndReservedInternalPath(t *testing.T) {
	if _, err := prepareSource(EmbedSource(nil), "."); err == nil {
		t.Fatal("expected error for EmbedSource(nil)")
	}

	appFS := fstest.MapFS{
		"public/index.php":  {Data: []byte("<?php echo 'ok';\n")},
		"php/bootstrap.php": {Data: []byte("<?php return [];\n")},
	}
	prepared, err := prepareSource(EmbedSource(appFS), ".")
	if err != nil {
		t.Fatalf("prepareSource(EmbedSource): %v", err)
	}
	if _, err := os.Stat(filepath.Join(prepared.appRoot, "public", "index.php")); err != nil {
		t.Fatalf("embedded public/index.php missing: %v", err)
	}
	if _, err := os.Stat(filepath.Join(prepared.helperDir, "db.php")); err != nil {
		t.Fatalf("framework db.php missing in embed mode: %v", err)
	}
	prepared.cleanup()
	if _, err := os.Stat(prepared.appRoot); !os.IsNotExist(err) {
		t.Fatalf("extracted embed root was not cleaned up: %v", err)
	}

	// Business embedded FS must not contain php/internal.
	rogueFS := fstest.MapFS{
		"php/bootstrap.php":     {Data: []byte("<?php return [];\n")},
		"php/internal/call.php": {Data: []byte("<?php echo 'hijack';\n")},
	}
	if _, err := prepareSource(EmbedSource(rogueFS), "."); err == nil || !strings.Contains(err.Error(), "php/internal") {
		t.Fatalf("expected php/internal rejection in embed mode, got %v", err)
	}
}
