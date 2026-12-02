package ghp

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"

	"github.com/sunnywoon/ghp/internal/phpassets"
)

type sourceKind int

const (
	sourceAuto sourceKind = iota
	sourceDisk
	sourceEmbed
)

// Source supplies an application's PHP files (public/ and php/). Construct one
// with DiskSource for development or EmbedSource for embedded production builds.
type Source struct {
	kind sourceKind
	dir  string
	fsys fs.FS
}

// DiskSource loads application PHP files directly from dir on disk. When dir is
// empty, the runtime uses Config.PHP.Root (default ".").
func DiskSource(dir string) Source {
	return Source{kind: sourceDisk, dir: dir}
}

// EmbedSource extracts application PHP files from fsys into a private temporary
// directory at startup and removes it on shutdown. The php/internal directory
// is reserved for the framework and must not exist in fsys.
func EmbedSource(fsys fs.FS) Source {
	return Source{kind: sourceEmbed, fsys: fsys}
}

type preparedSource struct {
	appRoot   string
	helperDir string
	cleanup   func()
}

func prepareSource(src Source, defaultRoot string) (preparedSource, error) {
	switch src.kind {
	case sourceAuto, sourceDisk:
		return prepareDiskSource(src.dir, defaultRoot)
	case sourceEmbed:
		return prepareEmbedSource(src.fsys)
	default:
		return preparedSource{}, fmt.Errorf("unknown PHP source kind %d", src.kind)
	}
}

func prepareDiskSource(dir, defaultRoot string) (preparedSource, error) {
	root := strings.TrimSpace(dir)
	if root == "" {
		root = strings.TrimSpace(defaultRoot)
	}
	if root == "" {
		root = "."
	}
	absRoot, err := filepath.Abs(root)
	if err != nil {
		return preparedSource{}, fmt.Errorf("resolve PHP source directory %q: %w", root, err)
	}

	reservedPath := filepath.Join(absRoot, "php", "internal")
	if _, err := os.Lstat(reservedPath); err == nil {
		return preparedSource{}, fmt.Errorf("php/internal is reserved for the ghp framework and must not exist in %q", absRoot)
	} else if !errors.Is(err, os.ErrNotExist) {
		return preparedSource{}, fmt.Errorf("check reserved path %q: %w", reservedPath, err)
	}

	if err := requirePHPFile(absRoot, "php/bootstrap.php"); err != nil {
		return preparedSource{}, err
	}

	helperDir, err := os.MkdirTemp("", "ghp-internal-")
	if err != nil {
		return preparedSource{}, fmt.Errorf("create framework PHP helper directory: %w", err)
	}
	cleanup := func() { _ = os.RemoveAll(helperDir) }
	if err := phpassets.MaterializeHelpers(helperDir); err != nil {
		cleanup()
		return preparedSource{}, err
	}

	return preparedSource{
		appRoot:   absRoot,
		helperDir: helperDir,
		cleanup:   cleanup,
	}, nil
}

func prepareEmbedSource(fsys fs.FS) (preparedSource, error) {
	if fsys == nil {
		return preparedSource{}, errors.New("embedded PHP source filesystem must not be nil")
	}

	if err := rejectReservedPaths(fsys); err != nil {
		return preparedSource{}, err
	}

	tempRoot, err := os.MkdirTemp("", "ghp-php-")
	if err != nil {
		return preparedSource{}, fmt.Errorf("create PHP source directory: %w", err)
	}
	cleanup := func() { _ = os.RemoveAll(tempRoot) }

	if err := os.CopyFS(tempRoot, fsys); err != nil {
		cleanup()
		return preparedSource{}, fmt.Errorf("extract embedded PHP sources: %w", err)
	}

	helperDir := filepath.Join(tempRoot, "php", "internal")
	if err := phpassets.MaterializeHelpers(helperDir); err != nil {
		cleanup()
		return preparedSource{}, err
	}

	if err := requirePHPFile(tempRoot, "php/bootstrap.php"); err != nil {
		cleanup()
		return preparedSource{}, err
	}

	return preparedSource{
		appRoot:   tempRoot,
		helperDir: helperDir,
		cleanup:   cleanup,
	}, nil
}

func rejectReservedPaths(fsys fs.FS) error {
	return fs.WalkDir(fsys, ".", func(path string, _ fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		lower := strings.ToLower(path)
		if lower == "php/internal" || strings.HasPrefix(lower, "php/internal/") {
			return fmt.Errorf("php/internal is reserved for the ghp framework and must not exist in embedded sources (%q)", path)
		}
		return nil
	})
}
