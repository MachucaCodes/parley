package config

import (
	"fmt"
	"os"
	"path/filepath"

	"github.com/adrg/xdg"
)

// The project used to be called whatscli (the app WhatsLingo). Its data
// folder was <config home>/whatscli, with the config file whatscli.config,
// and the models sat loose in <data home>. Moving them keeps an existing
// install linked to WhatsApp and keeps its chat history.

// MediaCacheDir is where media fetched for viewing goes (thumbnails, photos
// and videos opened in the app, voice notes). Files the user saves on
// purpose still go to DownloadPath. By default this is under $TMPDIR, which
// macOS empties of files left unused for a few days; the app keeps its own
// cache, and media whose WhatsApp link has expired falls back to the small
// preview embedded in the message.
//
// preview_path used to default to ~/Downloads, and that default was written
// into existing config files, so that value also means "use the default".
func MediaCacheDir() string {
	if p := Config.General.PreviewPath; p != "" && filepath.Clean(p) != filepath.Clean(GetHomeDir()+"Downloads") {
		return p
	}
	return filepath.Join(os.TempDir(), "parley", "media")
}

// ModelDir is where the translation and transcription models live.
func ModelDir() string {
	return filepath.Join(xdg.DataHome, "parley", "models")
}

// MigrateLegacyPaths moves an old whatscli install to the Parley locations.
// It only moves things whose new location does not exist yet, so it is safe
// to call on every start. Run it before anything opens those files.
func MigrateLegacyPaths() {
	migrateLegacyPaths(xdg.ConfigHome, xdg.DataHome)
}

func migrateLegacyPaths(configHome, dataHome string) {
	oldDir := filepath.Join(configHome, "whatscli")
	newDir := filepath.Join(configHome, "parley")
	// Move entry by entry: the new folder may already exist. On macOS the
	// app keeps its own files in Application Support/Parley, which on a
	// case-insensitive disk is the same folder as parley.
	if entries, err := os.ReadDir(oldDir); err == nil {
		for _, e := range entries {
			target := e.Name()
			if target == "whatscli.config" {
				target = "parley.config"
			}
			moveIfAbsent(filepath.Join(oldDir, e.Name()), filepath.Join(newDir, target))
		}
		if rest, err := os.ReadDir(oldDir); err == nil && len(rest) == 0 {
			_ = os.Remove(oldDir)
		} else if len(rest) > 0 {
			fmt.Fprintf(os.Stderr, "[migrate] %d files left in %s because Parley already has files with those names\n", len(rest), oldDir)
		}
	}
	for _, model := range []string{"translategemma-12b-it-Q4_K_M.gguf", "ggml-large-v3-turbo-q5_0.bin"} {
		moveIfAbsent(filepath.Join(dataHome, model), filepath.Join(dataHome, "parley", "models", model))
	}
}

func moveIfAbsent(from, to string) {
	if _, err := os.Stat(from); err != nil {
		return
	}
	if _, err := os.Stat(to); err == nil {
		return
	}
	if err := os.MkdirAll(filepath.Dir(to), 0o700); err != nil {
		fmt.Fprintf(os.Stderr, "[migrate] cannot create %s: %v\n", filepath.Dir(to), err)
		return
	}
	if err := os.Rename(from, to); err != nil {
		fmt.Fprintf(os.Stderr, "[migrate] cannot move %s to %s: %v\n", from, to, err)
		return
	}
	fmt.Fprintf(os.Stdout, "[migrate] moved %s to %s\n", from, to)
}
