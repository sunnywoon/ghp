package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"os"
	"time"
)

func phpExampleInterval() (time.Duration, error) {
	const variable = "GHP_PHP_CALL_EXAMPLE_INTERVAL"
	value := os.Getenv(variable)
	if value == "" {
		return 0, nil
	}
	interval, err := time.ParseDuration(value)
	if err != nil || interval <= 0 {
		return 0, fmt.Errorf("%s must be a positive duration such as 5s", variable)
	}
	return interval, nil
}

// runPHPExample shows how a Go goroutine can make a PHP call on each tick.
// The server passes phpcall.Call as call.
func runPHPExample(ctx context.Context, interval time.Duration, call func(context.Context, string, string, any) (json.RawMessage, error)) {
	ticker := time.NewTicker(interval)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			callCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
			result, err := call(callCtx, `App\Example\Report`, "run", map[string]any{"source": "ticker"})
			cancel()
			if err != nil {
				slog.Warn("PHP call example failed", "error", err)
				continue
			}
			slog.Info("PHP call example", "result", string(result))
		}
	}
}
