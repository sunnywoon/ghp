package ghp

import (
	"context"
	"errors"
	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"reflect"
	"runtime/debug"
	"slices"
	"strings"
	"syscall"
	"time"

	"github.com/dunglas/frankenphp"
	"github.com/sunnywoon/ghp/phpcall"
)

// Module registers application services and resources before startup.
type Module interface {
	Name() string
	Register(*App) error
}

// Option configures an application run.
type Option func(*runOptions)

type runOptions struct {
	config    Config
	hasConfig bool
	source    Source
	modules   []Module
}

// WithConfig sets the runtime configuration for the application.
func WithConfig(cfg Config) Option {
	return func(o *runOptions) {
		o.config = cfg.clone()
		o.hasConfig = true
	}
}

// WithSource sets how application PHP files (public/ and php/) are loaded.
func WithSource(src Source) Option {
	return func(o *runOptions) {
		o.source = src
	}
}

// WithModules registers one or more application modules in order.
func WithModules(modules ...Module) Option {
	return func(o *runOptions) {
		o.modules = append(o.modules, modules...)
	}
}

// App holds the services registered by modules. Configure it only during
// Module.Register. The process runs one App at a time.
type App struct {
	config          Config
	root            string
	helperDir       string
	pages           *frankenphp.Server
	http            []httpService
	workers         []worker
	cleanups        []func() error
	shutdownTimeout time.Duration
	phpOptions      []frankenphp.Option
}

type httpService struct {
	name   string
	server *http.Server
}

type worker struct {
	name string
	run  func(context.Context) error
}

// Config returns a copy of the resolved application configuration.
func (a *App) Config() Config {
	if a == nil {
		return Config{}
	}
	return a.config.clone()
}

// AddHTTP registers an HTTP service using the timeouts from Config.Server.
func (a *App) AddHTTP(name, addr string, handler http.Handler) error {
	return a.AddHTTPServer(name, &http.Server{
		Addr:              addr,
		Handler:           handler,
		ReadHeaderTimeout: a.config.Server.ReadHeaderTimeout,
		ReadTimeout:       a.config.Server.ReadTimeout,
		WriteTimeout:      a.config.Server.WriteTimeout,
		IdleTimeout:       a.config.Server.IdleTimeout,
	})
}

// AddHTTPServer gives the app ownership of an unstarted HTTP server with
// application-defined settings, such as read, write and idle timeouts.
func (a *App) AddHTTPServer(name string, server *http.Server) error {
	if name == "" || server == nil || server.Addr == "" || server.Handler == nil {
		return errors.New("HTTP service requires a name, address, and handler")
	}
	if slices.ContainsFunc(a.http, func(service httpService) bool { return service.name == name }) {
		return fmt.Errorf("HTTP service %q is already registered", name)
	}
	a.http = append(a.http, httpService{name: name, server: server})
	return nil
}

// AddWorker registers a background function that starts once PHP is ready.
// Workers should return when their context is canceled. An unexpected error
// shuts down the app; a nil return leaves other services running.
func (a *App) AddWorker(name string, fn func(context.Context) error) error {
	if name == "" || fn == nil {
		return errors.New("worker requires a name and function")
	}
	if slices.ContainsFunc(a.workers, func(w worker) bool { return w.name == name }) {
		return fmt.Errorf("worker %q is already registered", name)
	}
	a.workers = append(a.workers, worker{name: name, run: fn})
	return nil
}

// SetShutdownTimeout sets the graceful shutdown budget. On expiry the app
// force-closes HTTP and gives PHP up to one additional second to stop.
func (a *App) SetShutdownTimeout(timeout time.Duration) error {
	if timeout <= 0 {
		return errors.New("shutdown timeout must be positive")
	}
	a.shutdownTimeout = timeout
	return nil
}

// ConfigurePHP adds runtime options applied in registration order at startup.
func (a *App) ConfigurePHP(options ...frankenphp.Option) {
	a.phpOptions = append(a.phpOptions, options...)
}

// OnShutdown registers resource cleanup in reverse registration order. It runs
// after shutdown or when its deadline expires, and also if startup fails.
func (a *App) OnShutdown(fn func() error) error {
	if fn == nil {
		return errors.New("shutdown callback must not be nil")
	}
	a.cleanups = append(a.cleanups, fn)
	return nil
}

// Run starts the configured application and waits for SIGINT, SIGTERM, or a
// service error.
func Run(opts ...Option) error {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	// Restore normal signal behavior as soon as graceful shutdown is requested.
	restoreSignals := context.AfterFunc(ctx, stop)
	defer restoreSignals()
	return RunContext(ctx, opts...)
}

// RunContext starts the configured application and waits for cancellation or a
// service error.
func RunContext(ctx context.Context, opts ...Option) error {
	o := runOptions{config: DefaultConfig()}
	for _, opt := range opts {
		if opt != nil {
			opt(&o)
		}
	}
	if err := o.config.normalizeAndValidate(); err != nil {
		return fmt.Errorf("invalid config: %w", err)
	}

	prepared, err := prepareSource(o.source, o.config.PHP.Root)
	if err != nil {
		return err
	}
	defer prepared.cleanup()

	return runPrepared(ctx, o.config, prepared, o.modules)
}

func runPrepared(ctx context.Context, cfg Config, prepared preparedSource, modules []Module) error {
	app := &App{
		config:          cfg.clone(),
		root:            prepared.appRoot,
		helperDir:       prepared.helperDir,
		shutdownTimeout: cfg.Server.ShutdownTimeout,
	}
	defer func() {
		for _, closeResource := range slices.Backward(app.cleanups) {
			if err := closeResource(); err != nil {
				slog.Warn("application resource cleanup failed", "error", err)
			}
		}
	}()

	names := make([]string, len(modules))
	seen := make(map[string]bool, len(modules))
	for i, module := range modules {
		if module == nil {
			return fmt.Errorf("module at index %d is nil", i)
		}
		value := reflect.ValueOf(module)
		switch value.Kind() {
		case reflect.Chan, reflect.Func, reflect.Map, reflect.Pointer, reflect.Slice:
			if value.IsNil() {
				return fmt.Errorf("module at index %d is nil", i)
			}
		}
		name := module.Name()
		if strings.TrimSpace(name) == "" {
			return fmt.Errorf("module at index %d requires a name", i)
		}
		if seen[name] {
			return fmt.Errorf("module %q is already registered", name)
		}
		seen[name] = true
		names[i] = name
	}
	for i, module := range modules {
		if err := module.Register(app); err != nil {
			return fmt.Errorf("register module %q: %w", names[i], err)
		}
	}
	if ctx.Err() != nil {
		return nil
	}

	// Bind every address before starting PHP or serving any requests.
	listeners := make([]net.Listener, 0, len(app.http))
	defer func() {
		for _, listener := range listeners {
			_ = listener.Close()
		}
	}()
	for _, service := range app.http {
		listener, err := net.Listen("tcp", service.server.Addr)
		if err != nil {
			return fmt.Errorf("listen for HTTP service %q on %s: %w", service.name, service.server.Addr, err)
		}
		listeners = append(listeners, listener)
	}

	options := phpOptionsFromConfig(app.config.PHP)
	options = append(options, app.phpOptions...)
	if app.pages != nil {
		options = append(options, frankenphp.WithServer(app.pages))
	}
	stopPHP, err := phpcall.InitContext(app.root, options...)
	if err != nil {
		return err
	}

	return app.serve(ctx, listeners, stopPHP)
}

func phpOptionsFromConfig(cfg PHPConfig) []frankenphp.Option {
	var options []frankenphp.Option
	if cfg.NumThreads > 0 {
		options = append(options, frankenphp.WithNumThreads(cfg.NumThreads))
	}
	if cfg.MaxThreads > 0 {
		options = append(options, frankenphp.WithMaxThreads(cfg.MaxThreads))
	}
	if cfg.MaxWaitTime > 0 {
		options = append(options, frankenphp.WithMaxWaitTime(cfg.MaxWaitTime))
	}
	if cfg.MaxRequests > 0 {
		options = append(options, frankenphp.WithMaxRequests(cfg.MaxRequests))
	}
	if len(cfg.INI) > 0 {
		options = append(options, frankenphp.WithPhpIni(cfg.INI))
	}
	return options
}

func (a *App) serve(ctx context.Context, listeners []net.Listener, stopPHP func(context.Context) error) error {
	workerCtx, stopWorkers := context.WithCancel(ctx)
	defer stopWorkers()

	type completion struct {
		worker string
		err    error
	}
	events := make(chan completion, 2*len(a.http)+len(a.workers))
	pendingWorkers := make(map[string]bool, len(a.workers))
	for i, service := range a.http {
		listener := listeners[i]
		slog.Info("HTTP server listening", "service", service.name, "address", listener.Addr())
		go func() {
			err := service.server.Serve(listener)
			if err != nil && !errors.Is(err, http.ErrServerClosed) {
				err = fmt.Errorf("serve HTTP service %q: %w", service.name, err)
			} else {
				err = nil
			}
			events <- completion{err: err}
		}()
	}
	for _, worker := range a.workers {
		pendingWorkers[worker.name] = true
		go func() {
			err := worker.execute(workerCtx)
			if err != nil && !(errors.Is(err, context.Canceled) && workerCtx.Err() != nil) {
				err = fmt.Errorf("run worker %q: %w", worker.name, err)
				slog.Error("worker failed", "worker", worker.name, "error", err)
			} else {
				err = nil
			}
			events <- completion{worker: worker.name, err: err}
		}()
	}

	var result error
	pending := len(a.http) + len(a.workers)
	record := func(event completion) {
		pending--
		delete(pendingWorkers, event.worker)
		result = errors.Join(result, event.err)
	}
	for ctx.Err() == nil && result == nil {
		select {
		case <-ctx.Done():
		case event := <-events:
			record(event)
		}
	}

	shutdownCtx, cancel := context.WithTimeout(context.Background(), a.shutdownTimeout)
	defer cancel()
	stopWorkers()
	for _, service := range a.http {
		pending++
		go func() {
			err := service.server.Shutdown(shutdownCtx)
			if err != nil {
				err = fmt.Errorf("shutdown HTTP service %q: %w", service.name, err)
			}
			events <- completion{err: err}
		}()
	}

drain:
	for pending > 0 {
		select {
		case event := <-events:
			record(event)
		case <-shutdownCtx.Done():
			break drain
		}
	}
	if shutdownCtx.Err() != nil {
		for _, service := range a.http {
			if err := service.server.Close(); err != nil {
				result = errors.Join(result, fmt.Errorf("force close HTTP service %q: %w", service.name, err))
			}
		}
		// Include completions queued while the connections were closing.
		for len(events) > 0 {
			record(<-events)
		}
		for _, worker := range a.workers {
			if pendingWorkers[worker.name] {
				slog.Warn("worker still running at shutdown deadline", "worker", worker.name)
			}
		}
		result = errors.Join(result, fmt.Errorf("graceful shutdown: %w", shutdownCtx.Err()))
		// Give idle PHP threads time to shut down after forcing HTTP closed.
		phpCtx, cancelPHP := context.WithTimeout(context.Background(), min(a.shutdownTimeout, time.Second))
		defer cancelPHP()
		return errors.Join(result, stopPHP(phpCtx))
	}
	return errors.Join(result, stopPHP(shutdownCtx))
}

func (w worker) execute(ctx context.Context) (err error) {
	defer func() {
		if value := recover(); value != nil {
			// Do not wrap the panic value as an error: a panic with
			// context.Canceled must still count as a worker failure.
			err = fmt.Errorf("panic: %v\n%s", value, debug.Stack())
		}
	}()
	return w.run(ctx)
}
