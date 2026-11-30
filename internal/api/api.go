package api

import (
	"encoding/json"
	"net/http"

	"github.com/sunnywoon/ghp/internal/db"
)

func Handler() http.Handler {
	return NewHandler(nil)
}

func NewHandler(dbClient *db.Client) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /api/health", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	})
	mux.HandleFunc("GET /api/hello", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"message": "Hello from Go!"})
	})
	mux.HandleFunc("GET /api/db", func(w http.ResponseWriter, r *http.Request) {
		status := dbClient.Check(r.Context())
		code := http.StatusOK
		if status.Configured && !status.Connected {
			code = http.StatusServiceUnavailable
		}
		writeJSON(w, code, status)
	})
	return mux
}

func writeJSON(w http.ResponseWriter, statusCode int, payload any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(statusCode)
	_ = json.NewEncoder(w).Encode(payload)
}
