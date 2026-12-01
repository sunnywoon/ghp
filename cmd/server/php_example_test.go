package main

import (
	"context"
	"encoding/json"
	"testing"
	"testing/synctest"
	"time"
)

func TestPHPExampleTicks(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()

		const interval = 3 * time.Second
		var calls int
		done := make(chan struct{})
		go func() {
			defer close(done)
			runPHPExample(ctx, interval, func(callCtx context.Context, class, method string, args any) (json.RawMessage, error) {
				calls++
				if class != `App\Example\Report` || method != "run" || args.(map[string]any)["source"] != "ticker" {
					t.Errorf("unexpected PHP call %s::%s(%v)", class, method, args)
				}
				if deadline, ok := callCtx.Deadline(); !ok || time.Until(deadline) != 5*time.Second {
					t.Error("expected a five-second deadline")
				}
				return json.RawMessage(`{}`), nil
			})
		}()

		time.Sleep(interval - time.Millisecond)
		synctest.Wait()
		if calls != 0 {
			t.Errorf("calls before first tick = %d", calls)
		}
		time.Sleep(2*interval + time.Millisecond)
		synctest.Wait()
		if calls != 3 {
			t.Errorf("calls after three intervals = %d, want 3", calls)
		}
		cancel()
		<-done
	})
}
