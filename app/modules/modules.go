// Package modules assembles the services that make up this application.
package modules

import (
	"github.com/sunnywoon/ghp/app/modules/internalhttp"
	"github.com/sunnywoon/ghp/app/modules/web"
	"github.com/sunnywoon/ghp/framework"
)

// All is the application's module list. Add new services here.
func All() []framework.Module {
	return []framework.Module{web.Module{}, internalhttp.Module{}}
}
