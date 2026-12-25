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
	moveIfAbsent(oldDir, newDir)
	moveIfAbsent(filepath.Join(newDir, "whatscli.config"), filepath.Join(newDir, "parley.config"))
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
