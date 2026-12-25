package config

import (
	"os"
	"path/filepath"
	"testing"
)

func write(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
}

func read(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("%s: %v", path, err)
	}
	return string(b)
}

func TestMigrateLegacyPathsMovesOldInstall(t *testing.T) {
	home := t.TempDir()
	write(t, filepath.Join(home, "whatscli", "session.db"), "keys")
	write(t, filepath.Join(home, "whatscli", "whatscli.config"), "[general]")
	write(t, filepath.Join(home, "ggml-large-v3-turbo-q5_0.bin"), "model")

	migrateLegacyPaths(home, home)

	if got := read(t, filepath.Join(home, "parley", "session.db")); got != "keys" {
		t.Errorf("session.db = %q", got)
	}
	if got := read(t, filepath.Join(home, "parley", "parley.config")); got != "[general]" {
		t.Errorf("parley.config = %q", got)
	}
	if got := read(t, filepath.Join(home, "parley", "models", "ggml-large-v3-turbo-q5_0.bin")); got != "model" {
		t.Errorf("model = %q", got)
	}
	if _, err := os.Stat(filepath.Join(home, "whatscli")); !os.IsNotExist(err) {
		t.Errorf("old folder still there: %v", err)
	}
}

func TestMigrateLegacyPathsKeepsExistingParleyData(t *testing.T) {
	home := t.TempDir()
	write(t, filepath.Join(home, "whatscli", "session.db"), "old")
	write(t, filepath.Join(home, "parley", "session.db"), "new")

	migrateLegacyPaths(home, home)
	migrateLegacyPaths(home, home) // a second start changes nothing

	if got := read(t, filepath.Join(home, "parley", "session.db")); got != "new" {
		t.Errorf("session.db = %q, want the existing Parley one", got)
	}
	if got := read(t, filepath.Join(home, "whatscli", "session.db")); got != "old" {
		t.Errorf("old session.db = %q, want it left alone", got)
	}
}

// The Mac app creates Application Support/Parley before it starts the
// server, and on a case-insensitive disk that is the server's folder too.
func TestMigrateLegacyPathsIntoExistingFolder(t *testing.T) {
	home := t.TempDir()
	write(t, filepath.Join(home, "whatscli", "session.db"), "keys")
	write(t, filepath.Join(home, "whatscli", "messages.json"), "history")
	write(t, filepath.Join(home, "parley", "launch-hint.json"), "app cache")

	migrateLegacyPaths(home, home)

	for name, want := range map[string]string{"session.db": "keys", "messages.json": "history", "launch-hint.json": "app cache"} {
		if got := read(t, filepath.Join(home, "parley", name)); got != want {
			t.Errorf("%s = %q, want %q", name, got, want)
		}
	}
	if _, err := os.Stat(filepath.Join(home, "whatscli")); !os.IsNotExist(err) {
		t.Errorf("old folder still there: %v", err)
	}
}

func TestMediaCacheDirIgnoresOldDownloadsDefault(t *testing.T) {
	saved := Config.General.PreviewPath
	t.Cleanup(func() { Config.General.PreviewPath = saved })
	tmp := filepath.Join(os.TempDir(), "parley", "media")

	for _, p := range []string{"", GetHomeDir() + "Downloads", GetHomeDir() + "Downloads/"} {
		Config.General.PreviewPath = p
		if got := MediaCacheDir(); got != tmp {
			t.Errorf("preview_path %q: MediaCacheDir() = %q, want %q", p, got, tmp)
		}
	}
	Config.General.PreviewPath = "/Volumes/media/parley"
	if got := MediaCacheDir(); got != "/Volumes/media/parley" {
		t.Errorf("custom preview_path ignored: %q", got)
	}
}
