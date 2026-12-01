// Package phpcall invokes PHP instance methods in the embedded FrankenPHP runtime.
package phpcall

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"time"

	"github.com/dunglas/frankenphp"
)

const (
	scriptPath  = "/call.php"
	tokenEnv    = "GHP_PHP_CALL_TOKEN"
	tokenHeader = "X-GHP-PHP-Call-Token"
)

var callRuntime struct {
	sync.RWMutex
	server *frankenphp.Server
	token  string
}

// Init starts FrankenPHP with a dedicated, in-process server for Call alongside
// any servers supplied in options. Pass the application root from PHPSourceRoot
// and call the returned shutdown function before removing that root.
func Init(root string, options ...frankenphp.Option) (shutdown func(), err error) {
	callRuntime.Lock()
	defer callRuntime.Unlock()

	privateRoot := filepath.Join(root, "php", "internal")
	path := filepath.Join(privateRoot, scriptPath)
	info, err := os.Stat(path)
	if err != nil {
		return nil, fmt.Errorf("locate PHP call entry: %w", err)
	}
	if !info.Mode().IsRegular() {
		return nil, fmt.Errorf("PHP call entry %q must be a regular file", path)
	}

	var secret [32]byte
	if _, err := rand.Read(secret[:]); err != nil {
		return nil, fmt.Errorf("generate PHP call credential: %w", err)
	}
	token := hex.EncodeToString(secret[:])
	server, err := frankenphp.NewServer(privateRoot,
		frankenphp.WithServerName("phpcall"),
		frankenphp.WithServerEnv(map[string]string{tokenEnv: token}),
	)
	if err != nil {
		return nil, fmt.Errorf("configure PHP call server: %w", err)
	}
	options = append(options, frankenphp.WithServer(server))
	if err := frankenphp.Init(options...); err != nil {
		return nil, fmt.Errorf("start PHP runtime: %w", err)
	}
	callRuntime.server = server
	callRuntime.token = token

	return func() {
		callRuntime.Lock()
		defer callRuntime.Unlock()
		if callRuntime.server == server {
			callRuntime.server = nil
			callRuntime.token = ""
			frankenphp.Shutdown()
		}
	}, nil
}

// Call invokes a public instance method using trusted Go-supplied class and
// method names. Args may be a JSON-encodable map, slice, or nil. The raw JSON
// result can be decoded into a Go value with json.Unmarshal.
//
// A context deadline also sets a PHP execution time limit. Some blocking PHP
// operations can continue until they return, even after the context expires.
func Call(ctx context.Context, class, method string, args any) (json.RawMessage, error) {
	callRuntime.RLock()
	defer callRuntime.RUnlock()

	if callRuntime.server == nil {
		return nil, fmt.Errorf("PHP call runtime is not initialized")
	}
	if err := ctx.Err(); err != nil {
		return nil, err
	}

	body, err := json.Marshal(struct {
		Class  string `json:"class"`
		Method string `json:"method"`
		Args   any    `json:"args"`
	}{Class: class, Method: method, Args: args})
	if err != nil {
		return nil, fmt.Errorf("encode PHP call arguments: %w", err)
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, "http://phpcall.internal"+scriptPath, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set(tokenHeader, callRuntime.token)
	req.RemoteAddr = "127.0.0.1:0"

	var opts []frankenphp.RequestOption
	if deadline, ok := ctx.Deadline(); ok {
		seconds := max(1, int(math.Ceil(time.Until(deadline).Seconds())))
		opts = append(opts, frankenphp.WithRequestEnv(map[string]string{
			"GHP_PHP_CALL_TIMEOUT": strconv.Itoa(seconds),
		}))
	}

	rec := httptest.NewRecorder()
	err = callRuntime.server.ServeHTTP(rec, req, opts...)
	if ctxErr := ctx.Err(); ctxErr != nil {
		return nil, ctxErr
	}
	if err != nil {
		return nil, fmt.Errorf("execute PHP call: %w", err)
	}

	var response struct {
		Result json.RawMessage `json:"result"`
		Error  string          `json:"error"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &response); err != nil {
		return nil, fmt.Errorf("PHP call returned an invalid JSON response (HTTP %d)", rec.Code)
	}
	if rec.Code != http.StatusOK || response.Result == nil {
		if response.Error != "" {
			return nil, fmt.Errorf("PHP call failed (HTTP %d): %s", rec.Code, response.Error)
		}
		return nil, fmt.Errorf("PHP call failed (HTTP %d)", rec.Code)
	}
	return response.Result, nil
}
