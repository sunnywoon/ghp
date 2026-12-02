package internalhttp

import (
	"testing"

	"github.com/sunnywoon/ghp"
)

func TestDisabledModuleSkipsRegistration(t *testing.T) {
	// A zero App has Internal.Enabled == false and does not register a listener.
	if err := (Module{}).Register(&ghp.App{}); err != nil {
		t.Fatal(err)
	}
}
