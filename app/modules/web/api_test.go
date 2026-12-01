package web

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/sunnywoon/ghp/framework/db"
)

func TestHealthAndHello(t *testing.T) {
	h := newAPIHandler(nil)

	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/health", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("/api/health status = %d, want 200", rec.Code)
	}

	rec = httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/hello", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("/api/hello status = %d, want 200", rec.Code)
	}
}

func TestDBStatusUnconfigured(t *testing.T) {
	h := newAPIHandler(db.Open(""))

	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/db", nil))
	if rec.Code != http.StatusOK {
		t.Fatalf("/api/db status = %d, want 200", rec.Code)
	}

	var got db.Status
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatalf("unmarshal /api/db: %v", err)
	}
	if got.Configured || got.Connected {
		t.Fatalf("unexpected status: %+v", got)
	}
}

func TestDBStatusUnreachableReturns503(t *testing.T) {
	client := db.Open("postgres://ghp:CHANGE_ME@127.0.0.1:1/ghp?sslmode=disable")
	defer client.Close()

	h := newAPIHandler(client)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, httptest.NewRequest(http.MethodGet, "/api/db", nil))
	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("/api/db status = %d, want 503", rec.Code)
	}

	var got db.Status
	if err := json.Unmarshal(rec.Body.Bytes(), &got); err != nil {
		t.Fatalf("unmarshal /api/db: %v", err)
	}
	if !got.Configured || got.Connected || got.Error == "" {
		t.Fatalf("unexpected status: %+v", got)
	}
}
