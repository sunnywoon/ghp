package internalhttp

import "testing"

func TestUnconfiguredModuleSkipsRegistration(t *testing.T) {
	t.Setenv("GHP_INTERNAL_ADDR", "")
	// A disabled module can register even without an App to add a listener to.
	if err := (Module{}).Register(nil); err != nil {
		t.Fatal(err)
	}
}
