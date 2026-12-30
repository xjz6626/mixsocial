package sessionfile

import (
	"os"
	"path/filepath"
	"testing"
)

func TestSaveReplacesFileAndPreservesParent(t *testing.T) {
	dir := t.TempDir()
	if err := os.Chmod(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "session.json")
	if err := os.WriteFile(path, []byte("original"), 0o644); err != nil {
		t.Fatal(err)
	}
	old, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if err := Save(path, "replacement"); err != nil {
		t.Fatal(err)
	}
	current, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if os.SameFile(old, current) || current.Mode().Perm() != 0o600 {
		t.Fatalf("expected new private file, got %v", current)
	}
	parent, err := os.Stat(dir)
	if err != nil || parent.Mode().Perm() != 0o755 {
		t.Fatalf("parent = %v, err = %v", parent, err)
	}
	data, err := os.ReadFile(path)
	if err != nil || string(data) != `"replacement"` {
		t.Fatalf("session = %s, err = %v", data, err)
	}
}

func TestSaveCleansUpFailedReplacement(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "private")
	if err := Save(filepath.Join(dir, "session.json"), "value"); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(dir)
	if err != nil || info.Mode().Perm() != 0o700 {
		t.Fatalf("new directory = %v, err = %v", info, err)
	}
	if err := Save(dir, "cannot replace directory"); err == nil {
		t.Fatal("expected rename error")
	}
	entries, err := os.ReadDir(filepath.Dir(dir))
	if err != nil || len(entries) != 1 || entries[0].Name() != "private" {
		t.Fatalf("unexpected files after failure: %v, err = %v", entries, err)
	}
}
