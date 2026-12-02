// Package phpext demonstrates exposing Go functions to PHP via the ghp
// framework's native extension registration API (github.com/sunnywoon/ghp/phpext).
//
// Each business application owns and maintains its own C/Go extension files
// here so upgrading github.com/sunnywoon/ghp never requires merging C sources.
package phpext

// #cgo linux CFLAGS: -D_GNU_SOURCE
// #include "extension.h"
import "C"

import (
	"fmt"
	"runtime"
	"strings"
	"sync"
	"unsafe"

	"github.com/dunglas/frankenphp"
	frameworkext "github.com/sunnywoon/ghp/phpext"
)

// Version is reported by ghp_version() in PHP and can be overridden at build
// time via -ldflags "-X github.com/sunnywoon/ghp/example/app/phpext.Version=...".
var Version = "dev"

var registerOnce sync.Once

// Register registers the "ghp" example PHP extension with FrankenPHP.
// It must be called before frankenphp.Init (e.g. inside Module.Register).
func Register() {
	registerOnce.Do(func() {
		frameworkext.Register(unsafe.Pointer(&C.ghp_module_entry))
	})
}

//export go_ghp_version
func go_ghp_version() *C.zend_string {
	v := fmt.Sprintf("ghp/%s (%s)", Version, runtime.Version())
	return (*C.zend_string)(frankenphp.PHPString(v, false))
}

//export go_ghp_hello
func go_ghp_hello(name *C.zend_string) *C.zend_string {
	target := "world"
	if name != nil {
		if trimmed := strings.TrimSpace(frankenphp.GoString(unsafe.Pointer(name))); trimmed != "" {
			target = trimmed
		}
	}

	msg := fmt.Sprintf("Hello, %s, from Go extension!", target)
	return (*C.zend_string)(frankenphp.PHPString(msg, false))
}
