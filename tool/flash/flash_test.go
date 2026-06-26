// Copyright (c) 2026 Ekorau LLC

package flash

import (
	"bytes"
	"os"
	"path/filepath"
	"testing"

	"github.com/davidg238/porta/devsdk/exec"
)

// flashRunner fakes every shell-out Flash makes. It writes snapshot bytes for
// the `toit compile -o <snap>` step (so RetainSnapshot can read them) and
// returns a fixed UUID for `toit tool snapshot uuid`. Every other step succeeds
// with empty output.
type flashRunner struct{ uuid string }

func (r flashRunner) Run(name string, args ...string) ([]byte, error) {
	if hasArg(args, "compile") {
		if o := argAfter(args, "-o"); o != "" {
			_ = os.WriteFile(o, []byte("SUPERVISOR-SNAP"), 0o600)
		}
	}
	if hasArg(args, "snapshot") && hasArg(args, "uuid") {
		return []byte(r.uuid + "\n"), nil
	}
	return nil, nil
}

func hasArg(args []string, want string) bool {
	for _, a := range args {
		if a == want {
			return true
		}
	}
	return false
}

func argAfter(args []string, flag string) string {
	for i, a := range args {
		if a == flag && i+1 < len(args) {
			return args[i+1]
		}
	}
	return ""
}

// TestFlashRetainsSupervisorSnapshot proves a serial flash keeps the
// supervisor's snapshot in jag's decode cache. Without this, a panic from a
// flashed (non-OTA) supervisor can never be decoded — the snapshot lived only
// in the flash temp dir and was removed.
func TestFlashRetainsSupervisorSnapshot(t *testing.T) {
	cache := t.TempDir()
	t.Setenv("PORTA_SNAPSHOT_DIR", cache)

	// Pre-seed the envelope cache so FetchEnvelope is a cache hit (no curl).
	envDir := t.TempDir()
	t.Setenv("NODUS_ENVELOPE_DIR", envDir)
	if err := os.MkdirAll(filepath.Join(envDir, "v-test"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(envDir, "v-test", "firmware-esp32.envelope"), []byte("ENV"), 0o644); err != nil {
		t.Fatal(err)
	}

	ex := exec.NewExecutor(flashRunner{uuid: "super-uuid"}, &bytes.Buffer{}, false)
	out := &bytes.Buffer{}
	o := Opts{
		Port: "/dev/null", Chip: "esp32", SDK: "v-test",
		SSID: "net", PSK: "pw", Gateway: "host",
		Supervisor: "src/supervisor.toit", UseJagFlash: true,
	}
	if err := Flash(ex, out, o); err != nil {
		t.Fatalf("Flash: %v", err)
	}

	got, err := os.ReadFile(filepath.Join(cache, "super-uuid.snapshot"))
	if err != nil {
		t.Fatalf("supervisor snapshot not retained for panic decode: %v", err)
	}
	if string(got) != "SUPERVISOR-SNAP" {
		t.Errorf("retained snapshot = %q, want SUPERVISOR-SNAP", got)
	}
}
