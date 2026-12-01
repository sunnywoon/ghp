// Package phpext demonstrates exposing Go functions to PHP via FrankenPHP's
// native extension registration API (frankenphp.RegisterExtension).
//
// In FrankenPHP v1.14+, extensions can either be generated from Go directives
// (using `frankenphp extension-init`) or written with a PHP stub file
// (extension.stub.php), its generated arginfo header (extension_arginfo.h via
// php-src/build/gen_stub.php), a small C bridge (extension.h / extension.c),
// and exported Go functions using frankenphp.GoString / frankenphp.PHPString.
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
	"github.com/sunnywoon/ghp/framework/phpext"
)

// Version is reported by ghp_version() in PHP and can be overridden at build
// time via -ldflags "-X github.com/sunnywoon/ghp/app/phpext.Version=...".
var Version = "dev"

var registerOnce sync.Once

// Register registers the "ghp" PHP extension with FrankenPHP.
// It must be called before frankenphp.Init.
func Register() {
	registerOnce.Do(func() {
		phpext.Register(unsafe.Pointer(&C.ghp_module_entry))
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
