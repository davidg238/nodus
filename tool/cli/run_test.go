package cli

import (
	"bytes"
	"os"
	"strings"
	"testing"

	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/davidg238/porta/devsdk/exec"
)

// stubRunner: `toit version` → fixed SDK; `snapshot uuid` → fixed uuid (or empty
// when badUUID); compile/-o and snapshot-to-image/-o write canned files.
type stubRunner struct {
	sdk     string
	badUUID bool
}

func (s stubRunner) Run(name string, args ...string) ([]byte, error) {
	for i := 0; i < len(args); i++ {
		if args[i] == "version" {
			return []byte(s.sdk + "\n"), nil
		}
		if args[i] == "uuid" {
			if s.badUUID {
				return []byte("\n"), nil
			}
			return []byte("deadbeef-uuid\n"), nil
		}
	}
	for i := 0; i < len(args)-1; i++ {
		if args[i] == "-o" {
			if runArgsContain(args, "compile") {
				_ = os.WriteFile(args[i+1], []byte("SNAP"), 0o600)
			}
			if runArgsContain(args, "snapshot-to-image") {
				_ = os.WriteFile(args[i+1], []byte("IMG"), 0o600)
			}
		}
	}
	return nil, nil
}

func runArgsContain(args []string, want string) bool {
	for _, a := range args {
		if a == want {
			return true
		}
	}
	return false
}

func TestRunDeployHappyPath(t *testing.T) {
	api := newFakeAPI(t)
	api.chip, api.sdk = "esp32", "v2.0.0-alpha.192"
	t.Setenv("PORTA_SNAPSHOT_DIR", t.TempDir())
	c := apiclient.New(api.URL)
	ex := exec.NewExecutor(stubRunner{sdk: "v2.0.0-alpha.192"}, &bytes.Buffer{}, false)

	var buf bytes.Buffer
	err := runDeploy(&buf, c, ex, "aabbccddeeff", "/tmp/app.toit",
		deployOpts{Name: "blink", Lifecycle: "run-loop", Triggers: []string{"boot"}, Runlevel: 3}, false)
	if err != nil {
		t.Fatalf("runDeploy: %v", err)
	}
	if len(api.installs) != 1 || api.installs[0].Name != "blink" || api.installs[0].Lifecycle != "run-loop" {
		t.Fatalf("expected one install of blink run-loop, got %+v", api.installs)
	}
	if api.installs[0].ImageLen != 3 { // "IMG"
		t.Errorf("image len = %d, want 3", api.installs[0].ImageLen)
	}
	if got := buf.String(); !strings.Contains(got, "aabbccddeeff: built blink") || !strings.Contains(got, "enqueued run") {
		t.Errorf("confirmation = %q", got)
	}
}

func TestRunDeployBlocksOnUnknownIdentity(t *testing.T) {
	api := newFakeAPI(t) // chip/sdk left ""
	c := apiclient.New(api.URL)
	ex := exec.NewExecutor(stubRunner{sdk: "v2.0.0-alpha.192"}, &bytes.Buffer{}, false)
	if err := runDeploy(&bytes.Buffer{}, c, ex, "aabbccddeeff", "/tmp/app.toit",
		deployOpts{Name: "blink", Lifecycle: "run-once"}, true); err == nil {
		t.Fatal("expected block on unknown identity even with force")
	}
}

func TestRunDeployRefusesSDKMismatch(t *testing.T) {
	api := newFakeAPI(t)
	api.chip, api.sdk = "esp32", "v2.0.0-alpha.192"
	c := apiclient.New(api.URL)
	ex := exec.NewExecutor(stubRunner{sdk: "v9.9.9"}, &bytes.Buffer{}, false)
	if err := runDeploy(&bytes.Buffer{}, c, ex, "aabbccddeeff", "/tmp/app.toit",
		deployOpts{Name: "blink", Lifecycle: "run-once"}, false); err == nil {
		t.Fatal("expected SDK mismatch refusal")
	}
	if err := runDeploy(&bytes.Buffer{}, c, ex, "aabbccddeeff", "/tmp/app.toit",
		deployOpts{Name: "blink", Lifecycle: "run-once"}, true); err != nil {
		t.Errorf("--force should override: %v", err)
	}
	if len(api.installs) != 1 {
		t.Fatalf("expected one install after --force, got %d", len(api.installs))
	}
}

func TestRunDeploySetsPowerMode(t *testing.T) {
	api := newFakeAPI(t)
	api.chip, api.sdk = "esp32", "v2.0.0-alpha.192"
	t.Setenv("PORTA_SNAPSHOT_DIR", t.TempDir())
	c := apiclient.New(api.URL)
	ex := exec.NewExecutor(stubRunner{sdk: "v2.0.0-alpha.192"}, &bytes.Buffer{}, false)
	if err := runDeploy(&bytes.Buffer{}, c, ex, "aabbccddeeff", "/tmp/app.toit",
		deployOpts{Name: "blink", Lifecycle: "run-loop", PowerMode: "always-on"}, false); err != nil {
		t.Fatalf("runDeploy: %v", err)
	}
	var sawPower bool
	for _, cmd := range api.commands {
		if cmd.Verb == "set-power-mode" && cmd.Args["mode"] == "always-on" {
			sawPower = true
		}
	}
	if len(api.installs) != 1 || !sawPower {
		t.Errorf("expected one install + set-power-mode always-on, installs=%+v cmds=%+v", api.installs, api.commands)
	}
}

func TestRunDeployRetainsSnapshot(t *testing.T) {
	api := newFakeAPI(t)
	api.chip, api.sdk = "esp32", "v2.0.0-alpha.192"
	cache := t.TempDir()
	t.Setenv("PORTA_SNAPSHOT_DIR", cache)
	c := apiclient.New(api.URL)
	ex := exec.NewExecutor(stubRunner{sdk: "v2.0.0-alpha.192"}, &bytes.Buffer{}, false)
	if err := runDeploy(&bytes.Buffer{}, c, ex, "aabbccddeeff", "/tmp/app.toit",
		deployOpts{Name: "blink", Lifecycle: "run-loop", Triggers: []string{"boot"}, Runlevel: 3}, false); err != nil {
		t.Fatalf("runDeploy: %v", err)
	}
	if _, err := os.Stat(cache + "/deadbeef-uuid.snapshot"); err != nil {
		t.Errorf("expected retained snapshot in cache: %v", err)
	}
}

func TestRunDeployRetentionFailureIsNonFatal(t *testing.T) {
	api := newFakeAPI(t)
	api.chip, api.sdk = "esp32", "v2.0.0-alpha.192"
	t.Setenv("PORTA_SNAPSHOT_DIR", t.TempDir())
	c := apiclient.New(api.URL)
	ex := exec.NewExecutor(stubRunner{sdk: "v2.0.0-alpha.192", badUUID: true}, &bytes.Buffer{}, false)
	var buf bytes.Buffer
	if err := runDeploy(&buf, c, ex, "aabbccddeeff", "/tmp/app.toit",
		deployOpts{Name: "blink", Lifecycle: "run-loop", Triggers: []string{"boot"}, Runlevel: 3}, false); err != nil {
		t.Fatalf("runDeploy should succeed despite retention failure: %v", err)
	}
	if !strings.Contains(buf.String(), "warning") {
		t.Errorf("expected a retention warning, got %q", buf.String())
	}
	if len(api.installs) != 1 {
		t.Fatalf("expected the run install despite retention failure, got %d", len(api.installs))
	}
}

func TestNewRunCmdRegistersFlags(t *testing.T) {
	cmd := newRunCmd()
	if cmd.Use == "" || cmd.Flags().Lookup("device") == nil {
		t.Fatal("run cmd missing device flag")
	}
	for _, f := range []string{"name", "lifecycle", "trigger", "runlevel", "power-mode", "force", "verbose"} {
		if cmd.Flags().Lookup(f) == nil {
			t.Errorf("missing --%s flag", f)
		}
	}
}

func TestValidateDeployOpts(t *testing.T) {
	if err := validateDeployOpts(deployOpts{Lifecycle: "run-loop", Triggers: []string{"boot", "gpio-high=21", "interval=30"}, PowerMode: "always-on"}); err != nil {
		t.Errorf("valid opts rejected: %v", err)
	}
	if validateDeployOpts(deployOpts{Lifecycle: "forever"}) == nil {
		t.Error("bad lifecycle should error")
	}
	if validateDeployOpts(deployOpts{Triggers: []string{"wat"}}) == nil {
		t.Error("bad trigger should error")
	}
	if validateDeployOpts(deployOpts{Triggers: []string{"gpio-high=x"}}) == nil {
		t.Error("non-numeric trigger value should error")
	}
	if validateDeployOpts(deployOpts{PowerMode: "turbo"}) == nil {
		t.Error("bad power mode should error")
	}
}
