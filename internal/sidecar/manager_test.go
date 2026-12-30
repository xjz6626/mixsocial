package sidecar

import (
	"context"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(request *http.Request) (*http.Response, error) { return f(request) }

func TestResolveListen(t *testing.T) {
	tests := []struct {
		endpoint string
		listen   string
		local    bool
	}{
		{"http://127.0.0.1:18060", "127.0.0.1:18060", true},
		{"http://localhost:19000", "127.0.0.1:19000", true},
		{"https://example.com", "example.com:443", false},
	}
	for _, test := range tests {
		listen, local, err := resolveListen(test.endpoint)
		if err != nil {
			t.Fatalf("%s: %v", test.endpoint, err)
		}
		if listen != test.listen || local != test.local {
			t.Fatalf("%s = (%q, %v), want (%q, %v)", test.endpoint, listen, local, test.listen, test.local)
		}
	}
}

func TestReplaceEnv(t *testing.T) {
	result := replaceEnv([]string{"A=old", "B=keep"}, map[string]string{"A": "new", "C": "added"})
	values := make(map[string]string)
	for _, entry := range result {
		name, value, _ := strings.Cut(entry, "=")
		values[name] = value
	}
	if values["A"] != "new" || values["B"] != "keep" || values["C"] != "added" {
		t.Fatalf("unexpected environment: %#v", values)
	}
}

func TestManagerStartsAndStopsOwnedProcess(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("shell helper is Unix-only")
	}
	directory := t.TempDir()
	if err := os.Chmod(directory, 0o755); err != nil {
		t.Fatal(err)
	}
	helper := filepath.Join(directory, "fake sidecar")
	session := filepath.Join(directory, "session.json")
	// Preserve the first inode to check its creation mode after Ensure's chmod.
	const script = `#!/bin/sh
set -e
trap 'exit 0' TERM INT
printf '[]' > "$COOKIES_PATH"
mv "$COOKIES_PATH" "$COOKIES_PATH.first"
printf '[]' > "$COOKIES_PATH"
while :; do sleep 1; done
`
	if err := os.WriteFile(helper, []byte(script), 0o755); err != nil {
		t.Fatal(err)
	}

	client := &http.Client{Transport: roundTripFunc(func(request *http.Request) (*http.Response, error) {
		status := http.StatusServiceUnavailable
		if _, err := os.Stat(session + ".first"); err == nil {
			info, err := os.Stat(session)
			if err != nil {
				return nil, err
			}
			if info.Mode().Perm() != 0o600 {
				t.Errorf("recreated session before health check: %v", info.Mode())
			}
			status = http.StatusOK
		}
		return &http.Response{
			StatusCode: status,
			Header:     make(http.Header),
			Body:       io.NopCloser(strings.NewReader(`{"success":true,"data":{"service":"xiaohongshu-mcp"}}`)),
			Request:    request,
		}, nil
	})}
	manager, err := New(Config{
		Endpoint: "http://127.0.0.1:18060", Binary: helper,
		SessionPath: session,
		LogPath:     filepath.Join(directory, "sidecar.log"),
		HTTPClient:  client,
	})
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	if err := manager.Ensure(ctx); err != nil {
		t.Fatal(err)
	}
	if !manager.Owned() {
		t.Fatal("manager did not own the process it started")
	}
	if err := manager.Close(); err != nil {
		t.Fatal(err)
	}
	if manager.Owned() {
		t.Fatal("manager still owns a process after Close")
	}
	if info, err := os.Stat(session + ".first"); err != nil || info.Mode().Perm() != 0o600 {
		t.Fatalf("session at creation = %v, err = %v", info, err)
	}
	if info, err := os.Stat(directory); err != nil || info.Mode().Perm() != 0o755 {
		t.Fatalf("sidecar changed existing parent: %v, err = %v", info, err)
	}
}
