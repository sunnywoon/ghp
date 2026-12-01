// Package phpext registers native PHP extensions with FrankenPHP.
package phpext

import (
	"unsafe"

	"github.com/dunglas/frankenphp"
)

// Register adds a pointer to a native zend_module_entry. Register each entry
// once per process, before starting PHP.
func Register(entry unsafe.Pointer) {
	frankenphp.RegisterExtension(entry)
}
