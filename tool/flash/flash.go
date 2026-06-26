// Copyright (c) 2026 Ekorau LLC

package flash

import (
	"fmt"
	"io"
	"os"
	"path/filepath"

	"github.com/davidg238/nodus/tool/build"
	"github.com/davidg238/porta/devsdk/exec"
	"github.com/davidg238/porta/devsdk/provision"
)

// Opts are the resolved flash inputs.
type Opts struct {
	Port        string
	Chip        string // default esp32
	SDK         string // default = local `toit version`
	SSID        string
	PSK         string
	Gateway     string // host or host:port; defaults port to 6969
	Supervisor  string // path to src/supervisor.toit
	UseJagFlash bool   // spike result: true → single `jag flash --config`; false → firmware-tool flash --config
}

// Flash assembles the nodus boot-container envelope, injects WiFi + gateway
// config, and flashes the device over serial. It makes NO porta API call
// (identity arrives on the node's first report). ex narrates each step; the
// final summary line is written to out.
func Flash(ex *exec.Executor, out io.Writer, o Opts) error {
	gw, err := provision.ParseGateway(o.Gateway, 6969)
	if err != nil {
		return err
	}
	// 1. Base envelope for (chip, sdk).
	env, err := FetchEnvelope(ex, o.Chip, o.SDK)
	if err != nil {
		return err
	}
	// Work on a copy so the cached base stays pristine.
	work, err := os.MkdirTemp("", "nodus-flash-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(work)
	envCopy := filepath.Join(work, "firmware-"+o.Chip+".envelope")
	if err := copyFile(env, envCopy); err != nil {
		return err
	}
	// 2. Compile supervisor → -m32 image.
	snap := filepath.Join(work, "supervisor.snapshot")
	img := filepath.Join(work, "supervisor.image")
	if _, err := ex.Run("compile supervisor", "toit", "compile", "-s", "-o", snap, o.Supervisor); err != nil {
		return err
	}
	if _, err := ex.Run("relocate supervisor (-m32)", "toit", "tool", "snapshot-to-image", "-m32", "--format=binary", "-o", img, snap); err != nil {
		return err
	}
	// Retain the supervisor snapshot in jag's decode cache before the temp dir is
	// removed, so a later panic from this flashed (non-OTA) supervisor decodes
	// locally — mirrors the OTA deploy path. Best-effort: a retain failure just
	// means that panic must be decoded on the build host, so warn and continue.
	if _, rerr := build.RetainSnapshot(ex, snap); rerr != nil {
		fmt.Fprintf(out, "warning: supervisor snapshot not retained for panic decode: %v\n", rerr)
	}
	// 3. Install supervisor as boot container.
	if _, err := ex.Run("install supervisor (boot container)", "toit", "tool", "firmware", "-e", envCopy, "container", "install", "supervisor", img); err != nil {
		return err
	}
	// 4. Write device.json (wifi + porta groups).
	devJSON := filepath.Join(work, "device.json")
	if err := WriteDeviceConfig(devJSON, o.SSID, o.PSK, gw); err != nil {
		return err
	}
	// 5. Flash over serial via the spike-chosen channel.
	if o.UseJagFlash {
		_, err = ex.Run("flash over serial (jag)", "jag", "flash", envCopy, "--exclude-jaguar", "--config", devJSON, "--port", o.Port)
	} else {
		_, err = ex.Run("flash over serial (firmware tool)", "toit", "tool", "firmware", "-e", envCopy, "flash", "--config", devJSON, "--port", o.Port)
	}
	if err != nil {
		return err
	}
	fmt.Fprintf(out, "flashed %s on %s → polls %s:%d after boot\n", o.Chip, o.Port, gw.Host, gw.Port)
	return nil
}

func copyFile(src, dst string) error {
	b, err := os.ReadFile(src)
	if err != nil {
		return err
	}
	return os.WriteFile(dst, b, 0o644)
}
