// Package phpcall invokes PHP instance methods in the embedded FrankenPHP runtime.
package phpcall

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"time"

	"github.com/dunglas/frankenphp"
	"github.com/sunnywoon/ghp/internal/phpassets"
)

const (
	scriptPath      = "/call.php"
	tokenEnv        = "GHP_PHP_CALL_TOKEN"
	bootstrapEnv    = "GHP_BOOTSTRAP_PATH"
	tokenHeader     = "X-GHP-PHP-Call-Token"
	maxRequestBody  = 1 << 20
	maxResponseBody = 4 << 20
)

// ErrorCode classifies failures returned by the PHP call protocol.
type ErrorCode string

const (
	CodeProtocol ErrorCode = "protocol"
	CodeBusiness ErrorCode = "business"
	CodeRuntime  ErrorCode = "runtime"
	CodeTimeout  ErrorCode = "timeout"
)

// CallError describes a rejected or failed PHP call. Context deadline
// errors remain available through errors.Is.
type CallError struct {
	Code   ErrorCode
	Status int
	Err    error
}

func (e *CallError) Error() string {
	if e.Status != 0 {
		return fmt.Sprintf("PHP call %s (HTTP %d): %v", e.Code, e.Status, e.Err)
	}
	return fmt.Sprintf("PHP call %s: %v", e.Code, e.Err)
}

func (e *CallError) Unwrap() error { return e.Err }

var callRuntime struct {
	sync.Mutex
	current *phpRuntime
}

type phpRuntime struct {
	server    *frankenphp.Server
	token     string
	ctx       context.Context
	accepting bool // protected by callRuntime.Mutex
	inFlight  sync.WaitGroup
}

// Init starts PHP and returns a shutdown function that waits for PHP to stop.
func Init(root string, options ...frankenphp.Option) (func(), error) {
	stop, err := InitContext(root, options...)
	if err != nil {
		return nil, err
	}
	return func() { _ = stop(context.Background()) }, nil
}

// InitContext starts PHP with a dedicated in-process call server using the
// framework's embedded call.php entry point. Shutdown closes admission
// immediately and waits until PHP stops or the context ends. After a timeout
// native shutdown continues in the background. A new runtime cannot start until
// the old runtime has stopped.
func InitContext(root string, options ...frankenphp.Option) (func(context.Context) error, error) {
	bootstrapPath := filepath.Join(root, "php", "bootstrap.php")
	info, err := os.Stat(bootstrapPath)
	if err != nil {
		return nil, fmt.Errorf("locate PHP bootstrap: %w", err)
	}
	if !info.Mode().IsRegular() {
		return nil, fmt.Errorf("PHP bootstrap %q must be a regular file", bootstrapPath)
	}

	privateRoot, err := os.MkdirTemp("", "ghp-phpcall-")
	if err != nil {
		return nil, fmt.Errorf("create PHP call directory: %w", err)
	}
	cleanupPrivate := func() { _ = os.RemoveAll(privateRoot) }
	if err := phpassets.MaterializeCallDir(privateRoot); err != nil {
		cleanupPrivate()
		return nil, err
	}

	var secret [32]byte
	if _, err := rand.Read(secret[:]); err != nil {
		cleanupPrivate()
		return nil, fmt.Errorf("generate PHP call credential: %w", err)
	}
	token := hex.EncodeToString(secret[:])
	server, err := frankenphp.NewServer(privateRoot,
		frankenphp.WithServerName("phpcall"),
		frankenphp.WithServerEnv(map[string]string{
			tokenEnv:                  token,
			bootstrapEnv:              bootstrapPath,
			phpassets.FrameworkDirEnv: privateRoot,
		}),
	)
	if err != nil {
		cleanupPrivate()
		return nil, fmt.Errorf("configure PHP call server: %w", err)
	}
	callRuntime.Lock()
	if callRuntime.current != nil {
		callRuntime.Unlock()
		cleanupPrivate()
		return nil, errors.New("PHP call runtime is already initialized or shutting down")
	}
	runtimeCtx, cancelRuntime := context.WithCancel(context.Background())
	runtime := &phpRuntime{server: server, token: token, ctx: runtimeCtx}
	callRuntime.current = runtime
	callRuntime.Unlock()

	options = append(options, frankenphp.WithServer(server))
	if err := frankenphp.Init(options...); err != nil {
		cancelRuntime()
		callRuntime.Lock()
		callRuntime.current = nil
		callRuntime.Unlock()
		cleanupPrivate()
		return nil, fmt.Errorf("start PHP runtime: %w", err)
	}
	callRuntime.Lock()
	runtime.accepting = true
	callRuntime.Unlock()

	done := make(chan struct{})
	beginShutdown := sync.OnceFunc(func() {
		callRuntime.Lock()
		runtime.accepting = false
		callRuntime.Unlock()
		cancelRuntime()
		go func() {
			runtime.inFlight.Wait()
			frankenphp.Shutdown()
			cleanupPrivate()
			callRuntime.Lock()
			callRuntime.current = nil
			close(done)
			callRuntime.Unlock()
		}()
	})

	return func(ctx context.Context) error {
		beginShutdown()
		select {
		case <-done:
			return nil
		case <-ctx.Done():
			select {
			case <-done:
				return nil
			default:
				return fmt.Errorf("waiting for PHP runtime shutdown: %w", ctx.Err())
			}
		}
	}, nil
}

func acquireRuntime() (*phpRuntime, error) {
	callRuntime.Lock()
	defer callRuntime.Unlock()
	runtime := callRuntime.current
	if runtime == nil || !runtime.accepting {
		return nil, errors.New("PHP runtime is unavailable")
	}
	runtime.inFlight.Add(1)
	return runtime, nil
}

// ServeHTTP executes a request on a public server registered with InitContext.
// It shares the private call server's shutdown gate.
func ServeHTTP(server *frankenphp.Server, w http.ResponseWriter, r *http.Request, options ...frankenphp.RequestOption) error {
	runtime, err := acquireRuntime()
	if err != nil {
		return err
	}
	defer runtime.inFlight.Done()
	return runtime.serveHTTP(server, w, r, options...)
}

func (runtime *phpRuntime) serveHTTP(server *frankenphp.Server, w http.ResponseWriter, r *http.Request, options ...frankenphp.RequestOption) error {
	ctx, cancel := context.WithCancel(r.Context())
	stop := context.AfterFunc(runtime.ctx, cancel)
	defer stop()
	defer cancel()
	if runtime.ctx.Err() != nil {
		return runtime.ctx.Err()
	}
	err := server.ServeHTTP(w, r.WithContext(ctx), options...)
	if err == nil {
		err = ctx.Err()
	}
	return err
}

// Call invokes a public instance method using trusted Go-supplied class and
// method names. Args may be a JSON-encodable map, slice, or nil. The raw JSON
// result can be decoded into a Go value with json.Unmarshal.
//
// A context deadline also sets a PHP execution time limit. Some blocking PHP
// operations can continue until they return, even after the context expires.
func Call(ctx context.Context, class, method string, args any) (json.RawMessage, error) {
	if err := ctx.Err(); err != nil {
		return nil, contextError(err)
	}

	body, err := json.Marshal(struct {
		Class  string `json:"class"`
		Method string `json:"method"`
		Args   any    `json:"args"`
	}{Class: class, Method: method, Args: args})
	if err != nil {
		return nil, &CallError{Code: CodeProtocol, Err: fmt.Errorf("encode arguments: %w", err)}
	}

	if len(body) > maxRequestBody {
		return nil, &CallError{Code: CodeProtocol, Err: errors.New("request exceeds 1 MiB")}
	}
	runtime, err := acquireRuntime()
	if err != nil {
		return nil, &CallError{Code: CodeRuntime, Err: err}
	}
	defer runtime.inFlight.Done()

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "http://phpcall.internal"+scriptPath, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set(tokenHeader, runtime.token)
	req.RemoteAddr = "127.0.0.1:0"

	var opts []frankenphp.RequestOption
	if deadline, ok := ctx.Deadline(); ok {
		seconds := max(1, int(math.Ceil(time.Until(deadline).Seconds())))
		opts = append(opts, frankenphp.WithRequestEnv(map[string]string{
			"GHP_PHP_CALL_TIMEOUT": strconv.Itoa(seconds),
		}))
	}

	rec := &responseRecorder{header: make(http.Header)}
	err = runtime.serveHTTP(runtime.server, rec, req, opts...)
	if ctxErr := ctx.Err(); ctxErr != nil {
		return nil, contextError(ctxErr)
	}
	if errors.Is(err, frankenphp.ErrMaxWaitTimeExceeded) {
		return nil, &CallError{Code: CodeTimeout, Status: rec.status, Err: err}
	}
	if err != nil {
		return nil, &CallError{Code: CodeRuntime, Status: rec.status, Err: err}
	}
	if rec.overflow {
		return nil, &CallError{Code: CodeRuntime, Status: rec.status, Err: errors.New("response exceeds 4 MiB")}
	}

	var response struct {
		Result json.RawMessage `json:"result"`
		Code   ErrorCode       `json:"code"`
		Error  string          `json:"error"`
	}
	if err := json.Unmarshal(rec.body.Bytes(), &response); err != nil {
		return nil, &CallError{Code: CodeRuntime, Status: rec.status, Err: errors.New("invalid JSON response")}
	}
	if rec.status != http.StatusOK || response.Result == nil {
		switch response.Code {
		case CodeProtocol, CodeBusiness, CodeTimeout, CodeRuntime:
		default:
			response.Code = CodeRuntime
		}
		if response.Error == "" {
			response.Error = "missing result"
		}
		return nil, &CallError{Code: response.Code, Status: rec.status, Err: errors.New(response.Error)}
	}
	return response.Result, nil
}

func contextError(err error) error {
	if errors.Is(err, context.DeadlineExceeded) {
		return &CallError{Code: CodeTimeout, Err: err}
	}
	return err
}

// responseRecorder buffers one final HTTP response and discards excess bytes.
type responseRecorder struct {
	header   http.Header
	body     bytes.Buffer
	status   int
	overflow bool
}

func (r *responseRecorder) Header() http.Header { return r.header }

func (r *responseRecorder) WriteHeader(status int) {
	if r.status == 0 && status >= 200 {
		r.status = status
	}
}

func (r *responseRecorder) Write(p []byte) (int, error) {
	r.Flush()
	if !r.overflow {
		if len(p) > maxResponseBody-r.body.Len() {
			r.overflow = true
			r.body.Reset()
		} else {
			return r.body.Write(p)
		}
	}
	return len(p), nil
}

func (r *responseRecorder) Flush() { r.WriteHeader(http.StatusOK) }
