package db

import (
	"context"
	"errors"
	"strings"
	"testing"
	"time"
)

func TestOpenEmptyIsUnconfigured(t *testing.T) {
	client := Open("")
	defer client.Close()

	if client.DB() != nil {
		t.Fatalf("expected nil *sql.DB when unconfigured")
	}

	status := client.Check(context.Background())
	if status.Configured || status.Connected {
		t.Fatalf("unexpected status: %+v", status)
	}
	if status.Driver != DriverName {
		t.Fatalf("driver = %q, want %q", status.Driver, DriverName)
	}
	if status.Error == "" {
		t.Fatalf("expected explanatory error when unconfigured")
	}
}

func TestCheckUnreachableDegradesGracefully(t *testing.T) {
	client := Open("postgres://ghp:super_secret_pw@127.0.0.1:1/ghp?sslmode=disable")
	defer client.Close()

	ctx, cancel := context.WithTimeout(context.Background(), 500*time.Millisecond)
	defer cancel()

	status := client.Check(ctx)
	if !status.Configured {
		t.Fatalf("expected configured=true, got %+v", status)
	}
	if status.Connected {
		t.Fatalf("expected connected=false, got %+v", status)
	}
	if status.Error == "" {
		t.Fatalf("expected error message when database is unreachable")
	}
	if strings.Contains(status.Error, "super_secret_pw") {
		t.Fatalf("error leaked password: %q", status.Error)
	}
}

func TestSanitizeErrorMasksCredentials(t *testing.T) {
	urlErr := errors.New("connect failed for postgres://ghp:my_secret@db:5432/ghp")
	if got := sanitizeError(urlErr); strings.Contains(got, "my_secret") {
		t.Fatalf("URL password leaked: %q", got)
	}

	kvErr := errors.New("invalid conninfo: host=db password=my_secret dbname=ghp")
	if got := sanitizeError(kvErr); strings.Contains(got, "my_secret") {
		t.Fatalf("keyword password leaked: %q", got)
	}
}
