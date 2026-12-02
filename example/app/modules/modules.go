// Package modules assembles the services that make up this application.
package modules

import (
	"github.com/sunnywoon/ghp"
	"github.com/sunnywoon/ghp/example/app/modules/internalhttp"
	"github.com/sunnywoon/ghp/example/app/modules/web"
)

// All is the application's module list. Add new services here.
func All() []ghp.Module {
	return []ghp.Module{web.Module{}, internalhttp.Module{}}
}
