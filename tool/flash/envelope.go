// Copyright (c) 2026 Ekorau LLC

// Package flash orchestrates first-time serial flashing + provisioning of nodus
// nodes. It wraps `toit tool firmware` / `jag flash` (it is not an esptool
// reimplementation) and injects WiFi + gateway config via devsdk/provision.
package flash

import (
	"fmt"
	"os"
	"path/filepath"

	"github.com/davidg238/porta/devsdk/exec"
)

// envelopeCacheDir holds downloaded base envelopes, keyed by file name
// firmware-<chip>.envelope under <dir>/<sdk>/. Overridable via $NODUS_ENVELOPE_DIR.
func envelopeCacheDir(sdk string) string {
	if d := os.Getenv("NODUS_ENVELOPE_DIR"); d != "" {
		return filepath.Join(d, sdk)
	}
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".cache", "nodus", "envelopes", sdk)
}

// envelopeURL is the toitlang/envelopes release asset for (chip, sdk).
func envelopeURL(chip, sdk string) string {
	return fmt.Sprintf("https://github.com/toitlang/envelopes/releases/download/%s/firmware-%s.envelope.gz", sdk, chip)
}

// FetchEnvelope returns a path to the base firmware-<chip>.envelope for sdk,
// downloading + gunzipping into the cache on miss (re-used on hit). It shells
// `curl` + `gunzip` via ex so the steps are narrated.
func FetchEnvelope(ex *exec.Executor, chip, sdk string) (string, error) {
	dir := envelopeCacheDir(sdk)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	env := filepath.Join(dir, "firmware-"+chip+".envelope")
	if _, err := os.Stat(env); err == nil {
		return env, nil // cache hit
	}
	gz := env + ".gz"
	if _, err := ex.Run("download "+chip+" envelope ("+sdk+")", "curl", "-fL", "-o", gz, envelopeURL(chip, sdk)); err != nil {
		return "", err
	}
	if _, err := ex.Run("gunzip envelope", "gunzip", "-f", gz); err != nil {
		return "", err
	}
	return env, nil
}
