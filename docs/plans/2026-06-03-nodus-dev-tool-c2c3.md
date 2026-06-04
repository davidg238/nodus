# nodus dev tool (C2 `run`/`monitor`/`panic` + C3 `flash`) — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development
> (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps
> use checkbox (`- [ ]`) syntax for tracking. Use the **toit skills** (toit-exe,
> toit-envelope) for the C3 envelope/flash steps. This is the bite-sized expansion of the
> handoff `docs/plans/2026-06-03-nodus-dev-tool.md` (read it for the why); the porta source
> files named below are the literal spec for each port.

**Goal:** Build the `nodus` dev-machine Go CLI — a peer to `jag` — that compiles, relocates,
deploys (`run`), tails+decodes telemetry (`monitor`/`panic`), and first-time serial-flashes +
provisions (`flash`) ESP32 nodes for porta, built on the public `porta/devsdk` library.

**Architecture:** New Go module at `nodus/tool/` importing `github.com/davidg238/porta/devsdk`
(`apiclient` for gateway I/O, `exec` for narrated tool calls, `provision` for the
`firmware.config["porta"]` shape). C2 is a behavior-preserving **port** of porta's Toit-specific
CLI (`internal/portacli/{run,decode,panic,monitor}` + `internal/toolchain/{build,sdk,retain}`)
into `nodus/tool`. C3 adds the new `flash` capability (wrap `jag flash` + `toit tool firmware`,
inject WiFi + gateway config). Dependencies point one way: **nodus imports porta; porta imports
nothing from nodus.**

**Tech Stack:** Go 1.26 (`go1.26.3` present), `porta/devsdk` (local `replace` until porta tags),
`github.com/spf13/cobra`; `toit` + `jag` on PATH at SDK `v2.0.0-alpha.192` (`host/SDK_VERSION`).

---

## Prerequisites (verified 2026-06-03 — do not re-do)

- porta checkout at `~/workspaceToit/porta`, on `master`, devsdk C1 landed: `devsdk/{apiclient,exec,provision}`
  present, nested `{gateway.host,gateway.port}` shape merged (`22d101f`). `docs/DEVSDK.md` exists.
- `toit` + `jag` on PATH; `go1.26.3`. No `nodus/tool/` yet (clean slate).
- The nodus firmware companion (`src/gateway_config.toit`, `firmware.config["porta"]` reader) is
  **already landed + HW-verified + merged** (gateway-config branch). C3's "firmware companion"
  is therefore **verify-only**, NOT a build (the design doc predates that landing).
- `porta serve` is only needed for the manual-parity (Task 8) and HW (Task 13) steps, not for
  the `go build/test` loop. Start it with `~/workspaceToit/porta/porta serve --db /tmp/parity.db`
  (HTTP API defaults to `:6970`; set `PORTA_SERVER=http://localhost:6970`).

## Key design decisions (locked while researching the port)

1. **Package layout** (deviation from the handoff's flat `tool/*.go`, for testability — matches
   porta's `portacli` + `cmd/porta` split):
   - `tool/build/` — package `build` (renamed from porta's `toolchain`): `build.go`, `sdk.go`, `retain.go`.
   - `tool/cli/` — package `cli`: the cobra tree + all command logic + telemetry formatting.
   - `tool/cmd/nodus/` — package `main`: thin `main()` calling `cli.Execute()`.
2. **Drop `store.DataRow` + `toStoreRow`.** porta's `monitor.printMonitorRow` adapts
   `apiclient.DataRow` → `store.DataRow` only to feed `telemetry.FormatLine`. Both are porta
   `internal/` (un-importable). Port `FormatLine` as `formatLine(apiclient.DataRow)` directly and
   delete the adapter. Output is byte-identical (same fields), so ported tests still pass.
3. **Drop `resolve.go`.** It is db-direct (`control.ResolveNodeID` + `store`); `nodus` resolves
   selectors server-side via `apiclient` (pass the `-d` value straight through).
4. **Keep env var `$PORTA_SERVER`** and default `http://localhost:6970` (the server *is* porta).
5. **Tests that stand up porta's `internal/apisrv`+`internal/store` cannot be ported** (un-importable
   across modules). The pure-logic tests (fakeReader/fakeDecoder/stubRunner) port verbatim; the
   apisrv-backed E2E tests (`TestRunDeploy*`, `TestMonitorCmdE2EOverAPI`) are **re-hosted** on a
   local `httptest` fake porta-API server (`fakeAPI`, Task 6) that records writes and serves reads.
6. **Phase-1 review nits** (handoff C2 acceptance): live `-v` streaming via a local `streamingRunner`
   that satisfies `exec.Runner` (Task 7 — `exec.Runner` is an interface, so nodus injects its own
   impl without touching porta); and `validateDeployOpts` *before* the multi-second compile (Task 6).

## File Structure

| File | Responsibility |
|---|---|
| `tool/go.mod`, `tool/go.sum` | module `github.com/davidg238/nodus/tool`, `go 1.26`, `replace …/porta => ../../porta` |
| `tool/build/build.go` | `Build(ex, appPath)` → image bytes + snapshot path + cleanup (port of `toolchain/build.go`) |
| `tool/build/sdk.go` | `SDKVersion(ex)`, `CheckSDK(node, active)` (port of `toolchain/sdk.go`) |
| `tool/build/retain.go` | `RetainSnapshot(ex, snap)` → uuid; jag decode cache (port of `toolchain/retain.go`) |
| `tool/build/{build,sdk,retain}_test.go` | verbatim ports (fake `exec.Runner`) |
| `tool/cli/server.go` | `serverURL()`, `serverFlag`, `nowSec()` (port of `portacli/client.go`) |
| `tool/cli/device.go` | `deviceFlag(cmd, *string)` (extracted from `portacli/inspect.go:18`) |
| `tool/cli/duration.go` | `parseDurationSeconds(s)` (port of `internal/command/duration.go`) |
| `tool/cli/format.go` | `formatLine(apiclient.DataRow)` (port of `internal/telemetry/format.go`, retargeted) |
| `tool/cli/decode.go` | `panicDecoder`, `jagDecoder`, `renderPanic`, `panicSummary`, `panicTime`, `indentLines` |
| `tool/cli/monitor.go` | `telemetryReader`, `runMonitor`, `printMonitorRow`, `newMonitorCmd` |
| `tool/cli/panic.go` | `runPanicList`, `runPanicShow`, `tailReversed`, `newPanicCmd` |
| `tool/cli/run.go` | `deployOpts`, `validateDeployOpts`, `runDeploy`, `newRunCmd`, prompts |
| `tool/cli/exec_stream.go` | `streamingRunner` (live `-v` streaming `exec.Runner`) |
| `tool/cli/root.go` | `NewRootCmd()`, `Execute()` (mount run/monitor/panic + `--server`) |
| `tool/cli/*_test.go` | ported pure tests + the `fakeAPI` re-hosts |
| `tool/cli/apitest_test.go` | `fakeAPI` httptest server (records writes, serves reads) |
| `tool/cmd/nodus/main.go` | `package main` → `cli.Execute()` |
| `tool/flash/envelope.go` | C3: `(chip, sdk)`-keyed envelope fetch+cache (generalizes `host/build-envelope.sh`) |
| `tool/flash/device.go` | C3: build `device.json` (wifi + porta groups via `devsdk/provision`) |
| `tool/flash/flash.go` | C3: `Flash(...)` orchestration (assemble envelope, inject config, `jag flash`) |
| `tool/cli/flash_cmd.go` | C3: `newFlashCmd()` |
| `docs/PANIC-REPORTING.md` | C2: moved from porta, reworded (Toit payload + jag-decode recipe) |

---

# Part C2 — `nodus run` / `monitor` / `panic` (parity port)

## Task 1: Go module + `build` package

**Files:**
- Create: `tool/go.mod`, `tool/build/build.go`, `tool/build/sdk.go`, `tool/build/retain.go`
- Test: `tool/build/build_test.go`, `tool/build/sdk_test.go`, `tool/build/retain_test.go`

- [ ] **Step 1: Create the module manifest**

Create `tool/go.mod`:

```
module github.com/davidg238/nodus/tool

go 1.26

require (
	github.com/davidg238/porta v0.0.0
	github.com/spf13/cobra v1.8.1
)

replace github.com/davidg238/porta => ../../porta
```

(cobra version: use whatever `~/workspaceToit/porta/go.mod` pins — check with
`grep cobra ~/workspaceToit/porta/go.mod` and match it; `go mod tidy` will correct it anyway.)

- [ ] **Step 2: Port the three `build` source files**

For each, copy the porta source and change ONLY the package name (`toolchain` → `build`); the
`github.com/davidg238/porta/devsdk/exec` import is already absolute and stays:

- `~/workspaceToit/porta/internal/toolchain/build.go`  → `tool/build/build.go`  (`package build`)
- `~/workspaceToit/porta/internal/toolchain/sdk.go`    → `tool/build/sdk.go`    (`package build`)
- `~/workspaceToit/porta/internal/toolchain/retain.go` → `tool/build/retain.go` (`package build`)

(`retain.go` reads `$PORTA_SNAPSHOT_DIR` — keep that env var name; tests rely on it.)

- [ ] **Step 3: Port the three test files**

Copy and change `package toolchain` → `package build` (imports unchanged — they already use
`devsdk/exec`):

- `~/workspaceToit/porta/internal/toolchain/build_test.go`  → `tool/build/build_test.go`
- `~/workspaceToit/porta/internal/toolchain/sdk_test.go`    → `tool/build/sdk_test.go`
- `~/workspaceToit/porta/internal/toolchain/retain_test.go` → `tool/build/retain_test.go`

- [ ] **Step 4: Resolve deps and build**

Run: `cd ~/workspaceToit/nodus/tool && go mod tidy && go build ./... && go vet ./...`
Expected: success; `go.sum` written; `devsdk/exec` resolved via the `replace`.

- [ ] **Step 5: Run the build-package tests**

Run: `cd ~/workspaceToit/nodus/tool && go test ./build/...`
Expected: PASS (`TestBuildCompilesAndRelocates`, `TestSDKVersionParsesToitVersion`, `TestCheckSDK`,
`TestRetainSnapshotCopiesToCache`, `TestRetainSnapshotEmptyUUID`).

- [ ] **Step 6: Commit**

```bash
cd ~/workspaceToit/nodus
git add tool/go.mod tool/go.sum tool/build/
git commit -m "feat(tool): nodus/tool module + build package (port of porta toolchain)"
```

---

## Task 2: `cli` package foundation — server URL, device flag, duration

**Files:**
- Create: `tool/cli/server.go`, `tool/cli/device.go`, `tool/cli/duration.go`
- Test: `tool/cli/server_test.go`, `tool/cli/duration_test.go`

- [ ] **Step 1: Write `tool/cli/server.go`** (port of `portacli/client.go` + `nowSec` from `root.go`)

```go
package cli

import (
	"os"
	"time"
)

// serverFlag holds the value of the persistent --server flag (registered in root.go).
// Empty means "fall back to $PORTA_SERVER, then the default".
var serverFlag string

// serverURL resolves the porta server base URL: --server, then $PORTA_SERVER,
// then http://localhost:6970 (porta serve's default --http-port).
func serverURL() string {
	if serverFlag != "" {
		return serverFlag
	}
	if env := os.Getenv("PORTA_SERVER"); env != "" {
		return env
	}
	return "http://localhost:6970"
}

func nowSec() int64 { return time.Now().Unix() }
```

- [ ] **Step 2: Write `tool/cli/device.go`** (extracted from `portacli/inspect.go:18`)

```go
package cli

import "github.com/spf13/cobra"

// deviceFlag adds and reads the shared -d/--device flag (node name or MAC).
func deviceFlag(cmd *cobra.Command, dst *string) {
	cmd.Flags().StringVarP(dst, "device", "d", "", "node name or MAC")
	cmd.MarkFlagRequired("device")
}
```

- [ ] **Step 3: Write `tool/cli/duration.go`** (port of `internal/command/duration.go`, unexported)

```go
package cli

import (
	"fmt"
	"strconv"
)

// parseDurationSeconds parses a jag-style duration into whole seconds. Accepts a
// bare integer (seconds) or an integer with a unit suffix s/m/h/d.
func parseDurationSeconds(s string) (int64, error) {
	if s == "" {
		return 0, fmt.Errorf("empty duration")
	}
	mult := int64(1)
	body := s
	switch s[len(s)-1] {
	case 's':
		mult, body = 1, s[:len(s)-1]
	case 'm':
		mult, body = 60, s[:len(s)-1]
	case 'h':
		mult, body = 3600, s[:len(s)-1]
	case 'd':
		mult, body = 86400, s[:len(s)-1]
	}
	n, err := strconv.ParseInt(body, 10, 64)
	if err != nil {
		return 0, fmt.Errorf("invalid duration %q", s)
	}
	return n * mult, nil
}
```

- [ ] **Step 4: Write `tool/cli/server_test.go`** (port of `portacli/client_test.go`, `package cli`)

```go
package cli

import "testing"

func TestServerURLPrecedence(t *testing.T) {
	serverFlag = "http://flag:1"
	t.Setenv("PORTA_SERVER", "http://env:2")
	if got := serverURL(); got != "http://flag:1" {
		t.Errorf("flag should win: %q", got)
	}
	serverFlag = ""
	if got := serverURL(); got != "http://env:2" {
		t.Errorf("env should win: %q", got)
	}
	serverFlag = ""
	t.Setenv("PORTA_SERVER", "")
	if got := serverURL(); got != "http://localhost:6970" {
		t.Errorf("default should win: %q", got)
	}
}
```

- [ ] **Step 5: Write `tool/cli/duration_test.go`**

```go
package cli

import "testing"

func TestParseDurationSeconds(t *testing.T) {
	cases := []struct {
		in   string
		want int64
		ok   bool
	}{
		{"30", 30, true}, {"45s", 45, true}, {"5m", 300, true},
		{"2h", 7200, true}, {"1d", 86400, true}, {"", 0, false}, {"xx", 0, false},
	}
	for _, c := range cases {
		got, err := parseDurationSeconds(c.in)
		if c.ok && (err != nil || got != c.want) {
			t.Errorf("%q -> (%d,%v), want (%d,nil)", c.in, got, err, c.want)
		}
		if !c.ok && err == nil {
			t.Errorf("%q should have errored", c.in)
		}
	}
}
```

- [ ] **Step 6: Build and test**

Run: `cd ~/workspaceToit/nodus/tool && go build ./... && go test ./cli/...`
Expected: PASS.

- [ ] **Step 7: Commit**

```bash
cd ~/workspaceToit/nodus
git add tool/cli/server.go tool/cli/device.go tool/cli/duration.go tool/cli/server_test.go tool/cli/duration_test.go
git commit -m "feat(tool): cli foundation — serverURL, deviceFlag, duration parser"
```

---

## Task 3: Telemetry line formatting (`formatLine` over `apiclient.DataRow`)

**Files:**
- Create: `tool/cli/format.go`
- Test: `tool/cli/format_test.go`

This is the port of `internal/telemetry/format.go` retargeted from `store.DataRow` to
`apiclient.DataRow` (decision #2). Same field names, so the body is mechanical.

- [ ] **Step 1: Write `tool/cli/format.go`**

```go
package cli

import (
	"fmt"
	"math"
	"strconv"

	"github.com/davidg238/porta/devsdk/apiclient"
)

// formatLine renders one telemetry row for `nodus monitor`, with two fixed-width
// kind columns ("log    " / "metric "). Parity with porta's telemetry.FormatLine.
func formatLine(r apiclient.DataRow) string {
	if r.Kind != "metric" {
		return fmt.Sprintf("%d  log     %s", r.TS, r.Text)
	}
	return fmt.Sprintf("%d  metric  %s=%s", r.TS, r.Name, renderMetric(r))
}

func renderMetric(r apiclient.DataRow) string {
	switch r.ValueType {
	case "string":
		return r.Text
	case "bool":
		if asInt64(r.Value) != 0 {
			return "true"
		}
		return "false"
	case "float":
		f := asFloat64(r.Value)
		if math.IsNaN(f) || math.IsInf(f, 0) {
			return "null"
		}
		s := strconv.FormatFloat(f, 'f', -1, 64)
		if !containsAny(s, ".eE") {
			s += ".0"
		}
		return s
	case "int":
		return strconv.FormatInt(asInt64(r.Value), 10)
	default:
		return "null"
	}
}

func asInt64(v any) int64 {
	switch n := v.(type) {
	case int64:
		return n
	case float64:
		return int64(n)
	default:
		return 0
	}
}

func asFloat64(v any) float64 {
	switch n := v.(type) {
	case int64:
		return float64(n)
	case float64:
		return n
	default:
		return 0
	}
}

func containsAny(s, chars string) bool {
	for i := 0; i < len(s); i++ {
		for j := 0; j < len(chars); j++ {
			if s[i] == chars[j] {
				return true
			}
		}
	}
	return false
}
```

- [ ] **Step 2: Write `tool/cli/format_test.go`**

```go
package cli

import (
	"testing"

	"github.com/davidg238/porta/devsdk/apiclient"
)

func TestFormatLine(t *testing.T) {
	cases := []struct {
		row  apiclient.DataRow
		want string
	}{
		{apiclient.DataRow{TS: 100, Kind: "metric", Name: "pm", Value: int64(13), ValueType: "int"}, "100  metric  pm=13"},
		{apiclient.DataRow{TS: 101, Kind: "metric", Name: "t", Value: float64(20.5), ValueType: "float"}, "101  metric  t=20.5"},
		{apiclient.DataRow{TS: 102, Kind: "metric", Name: "t", Value: float64(13), ValueType: "float"}, "102  metric  t=13.0"},
		{apiclient.DataRow{TS: 103, Kind: "metric", Name: "door", Value: int64(1), ValueType: "bool"}, "103  metric  door=true"},
		{apiclient.DataRow{TS: 104, Kind: "metric", Name: "mode", Text: "auto", ValueType: "string"}, "104  metric  mode=auto"},
		{apiclient.DataRow{TS: 105, Kind: "log", Text: "started blink"}, "105  log     started blink"},
	}
	for _, c := range cases {
		if got := formatLine(c.row); got != c.want {
			t.Errorf("formatLine(%+v) = %q, want %q", c.row, got, c.want)
		}
	}
}
```

- [ ] **Step 3: Build and test**

Run: `cd ~/workspaceToit/nodus/tool && go test ./cli/...`
Expected: PASS.

- [ ] **Step 4: Commit**

```bash
cd ~/workspaceToit/nodus
git add tool/cli/format.go tool/cli/format_test.go
git commit -m "feat(tool): telemetry formatLine over apiclient.DataRow (drops store.DataRow adapter)"
```

---

## Task 4: Panic decode rendering (`decode.go`)

**Files:**
- Create: `tool/cli/decode.go`
- Test: `tool/cli/decode_test.go`

- [ ] **Step 1: Port `tool/cli/decode.go`**

Copy `~/workspaceToit/porta/internal/portacli/decode.go` verbatim, changing `package portacli`
→ `package cli`. Imports (`devsdk/apiclient`, `devsdk/exec`, stdlib) are unchanged. Confirm the
file defines: `panicDecoder` (interface), `jagDecoder`, `newJagDecoder`, `(jagDecoder).Decode`,
`panicTime`, `indentLines`, `renderPanic`, `panicSummary`.

- [ ] **Step 2: Port `tool/cli/decode_test.go`**

Copy `~/workspaceToit/porta/internal/portacli/decode_test.go` verbatim, changing `package portacli`
→ `package cli`. (It already imports only `devsdk/apiclient` + stdlib; `recordingRunner` satisfies
`exec.Runner`.)

- [ ] **Step 3: Build and test**

Run: `cd ~/workspaceToit/nodus/tool && go test ./cli/...`
Expected: PASS (`TestJagDecoder*`, `TestRenderPanic*`, `TestPanicSummary`).

- [ ] **Step 4: Commit**

```bash
cd ~/workspaceToit/nodus
git add tool/cli/decode.go tool/cli/decode_test.go
git commit -m "feat(tool): panic decode rendering (port of portacli/decode)"
```

---

## Task 5: `monitor` (core + cobra) — defines `telemetryReader` + test fakes

**Files:**
- Create: `tool/cli/monitor.go`
- Test: `tool/cli/monitor_test.go` (pure tests only; the apisrv E2E test is re-hosted in Task 7)

- [ ] **Step 1: Write `tool/cli/monitor.go`**

Port `~/workspaceToit/porta/internal/portacli/monitor.go` with these changes:
- `package portacli` → `package cli`.
- **Remove** the `internal/store` and `internal/telemetry` imports and the `toStoreRow` function.
- In `printMonitorRow`, replace `telemetry.FormatLine(toStoreRow(r))` with `formatLine(r)`.
- Replace `command.ParseDurationSeconds` → `parseDurationSeconds` (drop the `internal/command` import).

Result:

```go
package cli

import (
	"context"
	"fmt"
	"io"
	"time"

	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/spf13/cobra"
)

// telemetryReader is the slice of apiclient.Client that monitor/panic need, so the
// follow loop and panic browsers can be tested with an in-memory fake.
type telemetryReader interface {
	QueryTelemetryWindow(sel string, since, until int64, kind string, limit int) ([]apiclient.DataRow, error)
	QueryTelemetryAfter(sel string, after int64, kind string, limit int) ([]apiclient.DataRow, error)
}

// runMonitor is the testable core of `nodus monitor`. Prints the ts window
// [now-sinceS, now]; if follow, polls every pollInterval for rows past the highest
// id seen (exact id cursor). Returns nil on ctx cancellation (Ctrl-C).
func runMonitor(ctx context.Context, out io.Writer, c telemetryReader, dec panicDecoder,
	sel string, sinceS int64, kind string, follow bool,
	now func() int64, pollInterval time.Duration,
) error {
	until := now()
	rows, err := c.QueryTelemetryWindow(sel, until-sinceS, until, kind, 0)
	if err != nil {
		return err
	}
	var cursor int64
	for _, r := range rows {
		printMonitorRow(out, r, dec)
		if r.ID > cursor {
			cursor = r.ID
		}
	}
	if !follow {
		return nil
	}
	ticker := time.NewTicker(pollInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			if ctx.Err() == context.Canceled {
				return nil
			}
			return ctx.Err()
		case <-ticker.C:
			rows, err := c.QueryTelemetryAfter(sel, cursor, kind, 0)
			if err != nil {
				return err
			}
			for _, r := range rows {
				printMonitorRow(out, r, dec)
				if r.ID > cursor {
					cursor = r.ID
				}
			}
		}
	}
}

func newMonitorCmd() *cobra.Command {
	var device, since, kind string
	var follow, noDecode bool
	cmd := &cobra.Command{
		Use:   "monitor",
		Short: "Print a node's telemetry over the API; --follow tails new rows",
		RunE: func(cmd *cobra.Command, _ []string) error {
			sinceS := int64(3600)
			if since != "" {
				s, err := parseDurationSeconds(since)
				if err != nil {
					return err
				}
				sinceS = s
			}
			c := apiclient.New(serverURL())
			var dec panicDecoder
			if !noDecode {
				dec = newJagDecoder()
			}
			return runMonitor(cmd.Context(), cmd.OutOrStdout(), c, dec, device, sinceS, kind, follow, nowSec, 2*time.Second)
		},
	}
	deviceFlag(cmd, &device)
	cmd.Flags().StringVar(&since, "since", "", "look-back window, e.g. 30m, 1h (default 1h)")
	cmd.Flags().StringVar(&kind, "kind", "", "filter to 'log', 'metric', or 'panic'")
	cmd.Flags().BoolVarP(&follow, "follow", "f", false, "poll the server and tail new rows")
	cmd.Flags().BoolVar(&noDecode, "no-decode", false, "print raw panic blobs instead of running jag decode")
	return cmd
}

// printMonitorRow renders one telemetry row: kind:"panic" rows go through
// renderPanic; everything else uses formatLine.
func printMonitorRow(out io.Writer, r apiclient.DataRow, dec panicDecoder) {
	if r.Kind == "panic" {
		renderPanic(out, r, dec)
		return
	}
	fmt.Fprintln(out, formatLine(r))
}
```

- [ ] **Step 2: Write `tool/cli/monitor_test.go`** (PURE tests + shared fakes; NO apisrv)

Port the fakes (`fakeReader`, `dr`, `fakeDecoder`) and the four pure tests from porta's
`monitor_test.go` — but **omit** `TestMonitorCmdE2EOverAPI` and its `monitorTestServer` helper
(they import `internal/apisrv`+`store`; re-hosted in Task 7). Change `package portacli` → `package cli`:

```go
package cli

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/davidg238/porta/devsdk/apiclient"
)

// fakeReader is an in-memory telemetryReader (shared by monitor + panic tests).
type fakeReader struct {
	window     []apiclient.DataRow
	windowKind string
	after      [][]apiclient.DataRow
	afterCalls []int64
}

func (f *fakeReader) QueryTelemetryWindow(sel string, since, until int64, kind string, limit int) ([]apiclient.DataRow, error) {
	f.windowKind = kind
	return f.window, nil
}

func (f *fakeReader) QueryTelemetryAfter(sel string, after int64, kind string, limit int) ([]apiclient.DataRow, error) {
	f.afterCalls = append(f.afterCalls, after)
	if len(f.after) == 0 {
		return nil, nil
	}
	batch := f.after[0]
	f.after = f.after[1:]
	return batch, nil
}

func dr(id, ts int64, name string, value any, vtype string) apiclient.DataRow {
	return apiclient.DataRow{ID: id, TS: ts, Seq: id, Kind: "metric", Name: name, Value: value, ValueType: vtype}
}

// fakeDecoder: ok=true returns a canned 2-line trace; ok=false fails (no snapshot).
type fakeDecoder struct{ ok bool }

func (d fakeDecoder) Decode(blob string) (string, error) {
	if !d.ok {
		return "", errors.New("no snapshot")
	}
	return "UNHANDLED EXCEPTION: OUT_OF_BOUNDS\n  at main.foo", nil
}

func TestRunMonitorWindowPrintsAllScalars(t *testing.T) {
	f := &fakeReader{window: []apiclient.DataRow{
		dr(1, 100, "pm", int64(13), "int"),
		dr(2, 101, "t", float64(20.5), "float"),
		dr(3, 102, "door", int64(1), "bool"),
		{ID: 4, TS: 103, Kind: "metric", Name: "mode", Value: nil, Text: "auto", ValueType: "string"},
		{ID: 5, TS: 104, Kind: "log", Text: "started blink"},
	}}
	var out bytes.Buffer
	now := func() int64 { return 200 }
	if err := runMonitor(context.Background(), &out, f, nil, "dev", 200, "", false, now, 10*time.Millisecond); err != nil {
		t.Fatal(err)
	}
	want := []string{
		"100  metric  pm=13",
		"101  metric  t=20.5",
		"102  metric  door=true",
		"103  metric  mode=auto",
		"104  log     started blink",
	}
	got := strings.Split(strings.TrimRight(out.String(), "\n"), "\n")
	if len(got) != len(want) {
		t.Fatalf("got %d lines, want %d: %q", len(got), len(want), out.String())
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("line %d = %q, want %q", i, got[i], want[i])
		}
	}
}

func TestRunMonitorFollowDedupsByID(t *testing.T) {
	f := &fakeReader{
		window: []apiclient.DataRow{dr(1, 100, "pm", int64(13), "int"), dr(2, 101, "pm", int64(14), "int")},
		after:  [][]apiclient.DataRow{{dr(3, 102, "pm", int64(15), "int")}},
	}
	var out bytes.Buffer
	ctx, cancel := context.WithCancel(context.Background())
	now := func() int64 { return 200 }
	done := make(chan error, 1)
	go func() { done <- runMonitor(ctx, &out, f, nil, "dev", 200, "", true, now, 5*time.Millisecond) }()
	time.Sleep(40 * time.Millisecond)
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("runMonitor returned %v, want nil", err)
		}
	case <-time.After(500 * time.Millisecond):
		t.Fatal("runMonitor --follow did not exit after cancel")
	}
	if n := strings.Count(out.String(), "pm=15"); n != 1 {
		t.Fatalf("pm=15 printed %d times, want 1\n%s", n, out.String())
	}
	if len(f.afterCalls) == 0 || f.afterCalls[0] != 2 {
		t.Fatalf("first after cursor = %v, want 2", f.afterCalls)
	}
}

func TestRunMonitorKindFilterPassedThrough(t *testing.T) {
	f := &fakeReader{window: []apiclient.DataRow{{ID: 1, TS: 100, Kind: "log", Text: "hi"}}}
	var out bytes.Buffer
	now := func() int64 { return 200 }
	if err := runMonitor(context.Background(), &out, f, nil, "dev", 200, "log", false, now, 10*time.Millisecond); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "hi") {
		t.Errorf("out = %q", out.String())
	}
	if f.windowKind != "log" {
		t.Errorf("window kind = %q, want log", f.windowKind)
	}
}

func TestRunMonitorDecodesPanic(t *testing.T) {
	f := &fakeReader{window: []apiclient.DataRow{{ID: 1, TS: 100, Kind: "panic", Text: "BLOB"}}}
	var out bytes.Buffer
	now := func() int64 { return 200 }
	if err := runMonitor(context.Background(), &out, f, fakeDecoder{ok: true}, "dev", 200, "", false, now, time.Millisecond); err != nil {
		t.Fatal(err)
	}
	if s := out.String(); !strings.Contains(s, "‼ PANIC") || !strings.Contains(s, "OUT_OF_BOUNDS") {
		t.Errorf("got %q", s)
	}
}

func TestRunMonitorPanicFallback(t *testing.T) {
	f := &fakeReader{window: []apiclient.DataRow{{ID: 1, TS: 100, Kind: "panic", Text: "BLOB"}}}
	var out bytes.Buffer
	now := func() int64 { return 200 }
	if err := runMonitor(context.Background(), &out, f, fakeDecoder{ok: false}, "dev", 200, "", false, now, time.Millisecond); err != nil {
		t.Fatal(err)
	}
	if s := out.String(); !strings.Contains(s, "jag decode BLOB") || !strings.Contains(s, "no local snapshot") {
		t.Errorf("got %q", s)
	}
}
```

- [ ] **Step 3: Build and test**

Run: `cd ~/workspaceToit/nodus/tool && go test ./cli/...`
Expected: PASS.

- [ ] **Step 4: Commit**

```bash
cd ~/workspaceToit/nodus
git add tool/cli/monitor.go tool/cli/monitor_test.go
git commit -m "feat(tool): monitor (telemetry tail + panic-decode hook), port of portacli/monitor"
```

---

## Task 6: `panic list` / `panic show`

**Files:**
- Create: `tool/cli/panic.go`
- Test: `tool/cli/panic_test.go`

- [ ] **Step 1: Port `tool/cli/panic.go`**

Copy `~/workspaceToit/porta/internal/portacli/panic.go` with changes:
- `package portacli` → `package cli`.
- Drop the `internal/command` import; replace `command.ParseDurationSeconds` → `parseDurationSeconds`.
- Update help strings `porta panic list` → `nodus panic list` (cosmetic, in the error/usage text).

It uses `telemetryReader` (defined in monitor.go), `apiclient`, `text/tabwriter`, `cobra`,
`newJagDecoder`, `nowSec`, `deviceFlag`. Confirm it defines `tailReversed`, `runPanicList`,
`runPanicShow`, `newPanicCmd`, `newPanicListCmd`, `newPanicShowCmd`.

- [ ] **Step 2: Port `tool/cli/panic_test.go`**

Copy `~/workspaceToit/porta/internal/portacli/panic_test.go` verbatim, `package portacli` →
`package cli`. It reuses `fakeReader`/`fakeDecoder` (from monitor_test.go) and defines
`echoPanicDecoder` locally. No internal/ deps.

- [ ] **Step 3: Build and test**

Run: `cd ~/workspaceToit/nodus/tool && go test ./cli/...`
Expected: PASS (`TestRunPanicList*`, `TestRunPanicShow*`).

- [ ] **Step 4: Commit**

```bash
cd ~/workspaceToit/nodus
git add tool/cli/panic.go tool/cli/panic_test.go
git commit -m "feat(tool): panic list/show (port of portacli/panic)"
```

---

## Task 7: `run` (deploy) + `fakeAPI` test harness + validate-before-compile

**Files:**
- Create: `tool/cli/run.go`, `tool/cli/apitest_test.go`
- Test: `tool/cli/run_test.go`

porta's `run_test.go` stands up the real `apisrv`+`store`; those are un-importable. We re-host the
deploy tests on a local `httptest` fake porta-API server (`fakeAPI`) that records install/command
POSTs and serves a configurable identity, so assertions check recorded requests instead of db rows.

- [ ] **Step 1: Write `tool/cli/run.go`**

Port `~/workspaceToit/porta/internal/portacli/run.go` with changes:
- `package portacli` → `package cli`.
- Import the new build package as `"github.com/davidg238/nodus/tool/build"`; replace
  `toolchain.SDKVersion`→`build.SDKVersion`, `toolchain.CheckSDK`→`build.CheckSDK`,
  `toolchain.Build`→`build.Build`, `toolchain.RetainSnapshot`→`build.RetainSnapshot`.
- Update help text `porta flash` → `nodus flash` in the unknown-identity error.
- **New (Phase-1 nit):** add `validateDeployOpts(opts)` and call it in `newRunCmd`'s `RunE`
  *before* constructing the executor / calling `runDeploy` (so a bad lifecycle/trigger fails
  fast, before the multi-second compile). Add the function:

```go
// validateDeployOpts fails fast on a bad lifecycle / trigger / power-mode BEFORE
// the multi-second compile. The grammar mirrors porta's command.TriggersFromFlags
// and the run/power-mode validators; the server re-validates authoritatively.
func validateDeployOpts(opts deployOpts) error {
	switch opts.Lifecycle {
	case "", "run-once", "run-loop":
	default:
		return fmt.Errorf("invalid lifecycle %q (expected run-once or run-loop)", opts.Lifecycle)
	}
	switch opts.PowerMode {
	case "", "deep-sleep", "always-on":
	default:
		return fmt.Errorf("invalid power mode %q (expected deep-sleep or always-on)", opts.PowerMode)
	}
	for _, spec := range opts.Triggers {
		eq := strings.Index(spec, "=")
		if eq < 0 {
			if spec != "boot" {
				return fmt.Errorf("unknown trigger: %s", spec)
			}
			continue
		}
		typ := spec[:eq]
		if _, err := strconv.ParseInt(spec[eq+1:], 10, 64); err != nil {
			return fmt.Errorf("invalid trigger value: %s", spec)
		}
		switch typ {
		case "interval", "install", "gpio-high", "gpio-low", "gpio-touch":
		default:
			return fmt.Errorf("unknown trigger: %s", typ)
		}
	}
	return nil
}
```

  Add `"strconv"` to run.go's imports. In `newRunCmd`'s `RunE`, after the name/lifecycle/trigger
  prompts and before `c := apiclient.New(...)`, insert:

```go
			if err := validateDeployOpts(opts); err != nil {
				return err
			}
```

  Keep `runDeploy`'s signature and body identical to porta's (the SDK guard, build, install,
  retain, optional set-power-mode). Keep the `streamingRunner` wiring from Step 2 below.

- [ ] **Step 2: Add live `-v` streaming runner** — create `tool/cli/exec_stream.go`

`exec.Runner` is an interface; inject a streaming impl when verbose so child output appears live
(porta's `ExecRunner` buffers via `CombinedOutput`). In `newRunCmd`'s `RunE`, replace
`exec.NewExecutor(exec.ExecRunner{}, cmd.OutOrStdout(), verbose)` with
`exec.NewExecutor(newRunner(cmd.OutOrStdout(), verbose), cmd.OutOrStdout(), verbose)`.

```go
package cli

import (
	"bytes"
	"io"
	"os/exec"
)

// streamingRunner satisfies devsdk/exec.Runner. When verbose, it tees child
// stdout+stderr to w live (and still returns combined output for the caller);
// otherwise it behaves like the default combined-output runner.
type streamingRunner struct {
	w       io.Writer
	verbose bool
}

// newRunner picks the live-streaming runner when verbose, else the plain one.
func newRunner(w io.Writer, verbose bool) streamingRunner {
	return streamingRunner{w: w, verbose: verbose}
}

func (r streamingRunner) Run(name string, args ...string) ([]byte, error) {
	cmd := exec.Command(name, args...)
	var buf bytes.Buffer
	if r.verbose {
		cmd.Stdout = io.MultiWriter(&buf, r.w)
		cmd.Stderr = io.MultiWriter(&buf, r.w)
	} else {
		cmd.Stdout = &buf
		cmd.Stderr = &buf
	}
	err := cmd.Run()
	return buf.Bytes(), err
}
```

- [ ] **Step 3: Write `tool/cli/apitest_test.go`** — the fake porta API server

```go
package cli

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// recordedInstall / recordedCommand capture what the client POSTed.
type recordedInstall struct {
	Name      string
	Lifecycle string
	Runlevel  string
	Triggers  []string
	ImageLen  int
}
type recordedCommand struct {
	Verb string
	Args map[string]any
}

// fakeAPI is an httptest server mimicking the porta control-plane endpoints the
// apiclient hits. It serves a configurable identity + telemetry and records writes.
type fakeAPI struct {
	*httptest.Server
	t        *testing.T
	chip     string
	sdk      string
	installs []recordedInstall
	commands []recordedCommand
}

func newFakeAPI(t *testing.T) *fakeAPI {
	t.Helper()
	f := &fakeAPI{t: t}
	mux := http.NewServeMux()
	mux.HandleFunc("/api/nodes/", func(w http.ResponseWriter, r *http.Request) {
		path := strings.TrimPrefix(r.URL.Path, "/api/nodes/")
		// .../{sel}, .../{sel}/containers, .../{sel}/commands, .../{sel}/telemetry
		switch {
		case strings.HasSuffix(path, "/containers") && r.Method == http.MethodPost:
			f.handleInstall(w, r)
		case strings.HasSuffix(path, "/commands") && r.Method == http.MethodPost:
			f.handleCommand(w, r)
		case strings.HasSuffix(path, "/telemetry") && r.Method == http.MethodGet:
			writeEnvelope(w, map[string]any{"rows": []any{}})
		case r.Method == http.MethodGet: // GET .../{sel} → identity
			writeEnvelope(w, map[string]any{"chip": f.chip, "sdk": f.sdk})
		default:
			http.Error(w, `{"ok":false,"error":"unhandled"}`, http.StatusNotFound)
		}
	})
	f.Server = httptest.NewServer(mux)
	t.Cleanup(f.Server.Close)
	return f
}

func writeEnvelope(w http.ResponseWriter, data any) {
	raw, _ := json.Marshal(data)
	_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "data": json.RawMessage(raw)})
}

func (f *fakeAPI) handleInstall(w http.ResponseWriter, r *http.Request) {
	if err := r.ParseMultipartForm(1 << 20); err != nil {
		f.t.Fatalf("parse multipart: %v", err)
	}
	rec := recordedInstall{
		Name:      r.FormValue("name"),
		Lifecycle: r.FormValue("lifecycle"),
		Runlevel:  r.FormValue("runlevel"),
		Triggers:  r.MultipartForm.Value["trigger"],
	}
	if fh := r.MultipartForm.File["image"]; len(fh) > 0 {
		file, _ := fh[0].Open()
		b, _ := io.ReadAll(file)
		rec.ImageLen = len(b)
		file.Close()
	}
	f.installs = append(f.installs, rec)
	writeEnvelope(w, map[string]any{"command_id": 1, "node_id": "aabbccddeeff", "size": rec.ImageLen})
}

func (f *fakeAPI) handleCommand(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Verb string          `json:"verb"`
		Args json.RawMessage `json:"args"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		f.t.Fatalf("decode command: %v", err)
	}
	args := map[string]any{}
	_ = json.Unmarshal(body.Args, &args)
	f.commands = append(f.commands, recordedCommand{Verb: body.Verb, Args: args})
	writeEnvelope(w, map[string]any{"command_id": 2, "node_id": "aabbccddeeff"})
}
```

- [ ] **Step 4: Write `tool/cli/run_test.go`** — deploy tests on the fake API

Re-host porta's run tests using `fakeAPI` + the `stubRunner` (copied from porta's run_test.go).
Note `runDeploy(out, c *apiclient.Client, ex, sel, appPath, opts, force)` keeps its signature;
`c = apiclient.New(api.URL)`.

```go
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
```

- [ ] **Step 5: Build and test**

Run: `cd ~/workspaceToit/nodus/tool && go build ./... && go vet ./... && go test ./...`
Expected: PASS (all build + cli tests).

- [ ] **Step 6: Commit**

```bash
cd ~/workspaceToit/nodus
git add tool/cli/run.go tool/cli/exec_stream.go tool/cli/apitest_test.go tool/cli/run_test.go
git commit -m "feat(tool): run (deploy) + fakeAPI harness + validate-before-compile + live -v streaming"
```

---

## Task 8: Root command, binary, and monitor E2E over the fake API

**Files:**
- Create: `tool/cli/root.go`, `tool/cmd/nodus/main.go`
- Test: `tool/cli/root_test.go`

- [ ] **Step 1: Write `tool/cli/root.go`**

```go
// Package cli is the nodus dev-tool command tree (peer to jag): the Toit-specific
// verbs (run/monitor/panic/flash) built on porta/devsdk. Neutral fleet ops
// (scan/device/log/ping/container) stay on the `porta` binary.
package cli

import (
	"context"
	"os"
	"os/signal"
	"syscall"

	"github.com/spf13/cobra"
)

// NewRootCmd builds the nodus command tree.
func NewRootCmd() *cobra.Command {
	root := &cobra.Command{
		Use:   "nodus",
		Short: "nodus — Toit dev tool for porta nodes (compile, deploy, flash, decode)",
	}
	root.PersistentFlags().StringVar(&serverFlag, "server", "",
		"porta server base URL (default $PORTA_SERVER or http://localhost:6970)")
	root.AddCommand(
		newRunCmd(),
		newMonitorCmd(),
		newPanicCmd(),
	)
	return root
}

// Execute runs the nodus CLI; the root context cancels on SIGINT/SIGTERM so
// `monitor --follow` exits cleanly.
func Execute() error {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	return NewRootCmd().ExecuteContext(ctx)
}
```

- [ ] **Step 2: Write `tool/cmd/nodus/main.go`**

```go
package main

import (
	"fmt"
	"os"

	"github.com/davidg238/nodus/tool/cli"
)

func main() {
	if err := cli.Execute(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
```

- [ ] **Step 3: Write `tool/cli/root_test.go`** — monitor E2E over the fake API

This replaces porta's `TestMonitorCmdE2EOverAPI` (which used apisrv+store) with the fake server.
`fakeAPI` (Task 7) serves an empty telemetry window by default; extend it to serve canned rows so
the command path is exercised end-to-end through cobra.

First, add a `rows` field + telemetry handler to `fakeAPI` in `apitest_test.go`:

```go
// (add to fakeAPI struct in apitest_test.go)
//   rows []map[string]any   // wire-shaped telemetry rows
// (replace the telemetry case body in newFakeAPI's mux with:)
//   case strings.HasSuffix(path, "/telemetry") && r.Method == http.MethodGet:
//       writeEnvelope(w, map[string]any{"rows": f.rows})
```

Then the test:

```go
package cli

import (
	"bytes"
	"strings"
	"testing"
)

func TestMonitorCmdE2EOverAPI(t *testing.T) {
	api := newFakeAPI(t)
	api.rows = []map[string]any{
		{"id": 1, "ts": nowSec() - 30, "seq": 0, "kind": "metric", "name": "pm", "value": 42, "value_type": "int"},
	}
	root := NewRootCmd()
	var out bytes.Buffer
	root.SetOut(&out)
	root.SetArgs([]string{"--server", api.URL, "monitor", "-d", "aabbccddeeff", "--since", "1h"})
	if err := root.Execute(); err != nil {
		t.Fatalf("monitor cmd: %v", err)
	}
	if !strings.Contains(out.String(), "metric  pm=42") {
		t.Fatalf("out = %q", out.String())
	}
}

func TestRootMountsToitVerbs(t *testing.T) {
	root := NewRootCmd()
	for _, name := range []string{"run", "monitor", "panic"} {
		if _, _, err := root.Find([]string{name}); err != nil {
			t.Errorf("root missing %q command: %v", name, err)
		}
	}
}
```

- [ ] **Step 4: Build the binary, vet, and run the full suite**

Run:
```
cd ~/workspaceToit/nodus/tool && go build ./... && go vet ./... && go test ./... && go build -o /tmp/nodus ./cmd/nodus && /tmp/nodus --help
```
Expected: all tests PASS; `--help` lists `run`, `monitor`, `panic`.

- [ ] **Step 5: Manual parity check (requires `porta serve` + a reported node)**

```
~/workspaceToit/porta/porta serve --db /tmp/parity.db &   # API on :6970
export PORTA_SERVER=http://localhost:6970
```
With a node that has reported (chip/sdk populated), compare against a porta checkout at the
pre-removal commit:
- `/tmp/nodus run examples/hello/hello.toit -d <node> --lifecycle run-once --trigger boot -v`
  → compiles, relocates, delivers, enqueues run, retains snapshot (same output as `porta run`).
- `/tmp/nodus monitor -d <node> --follow` → tails telemetry; `kind:"panic"` rows auto-decode.
- `/tmp/nodus panic list` / `/tmp/nodus panic show` → work.

Record the comparison in the task notes (use superpowers:verification-before-completion — paste
the actual output, do not assert from memory).

- [ ] **Step 6: Move the panic-reporting doc into nodus** (design C2)

```bash
cp ~/workspaceToit/porta/docs/PANIC-REPORTING.md ~/workspaceToit/nodus/docs/PANIC-REPORTING.md
```
Reword the copy: keep the Toit panic payload + `jag decode` recipe; replace porta-internal
references with a pointer to `porta/docs/PROTOCOL.md` for the neutral `kind:"panic"` envelope, and
note the producer is `src/trace_service.toit`. (Removal of porta's copy is porta-repo work — §4.)

- [ ] **Step 7: Commit**

```bash
cd ~/workspaceToit/nodus
git add tool/cli/root.go tool/cmd/nodus/main.go tool/cli/root_test.go tool/cli/apitest_test.go docs/PANIC-REPORTING.md
git commit -m "feat(tool): nodus root cmd + binary + monitor E2E; move PANIC-REPORTING.md into nodus"
```

**C2 acceptance:** `cd tool && go build ./... && go vet ./... && go test ./...` green; the binary
builds; manual parity (Step 5) matches `porta run`/`monitor`/`panic`. After this is verified,
the porta-side removal (handoff §4) is unblocked — coordinate with a porta-repo session; do NOT
let porta drop `porta run` until `nodus run` is proven at parity.

---

# Part C3 — `nodus flash` (first-time serial provision)

> **Gate:** Task 9 (the injection spike) MUST pass before Tasks 10-12 — it decides the
> provisioning mechanism the rest depend on. The firmware companion is already landed
> (gateway-config), so C3 is flasher orchestration + verification only.

## Task 9: SPIKE — `firmware.config["porta"]` injection mechanism (HW)

**Files:** none (a manual HW spike; record findings in a task note + update this plan's Task 11).

The handoff/design §7.1 leaves one open question: does `jag flash --config device.json` surface
the nested `porta` group at runtime `firmware.config["porta"]` as a Map? Memory already proved the
**firmware-tool** `flash --config` path works and that `jag flash` *drops* baked envelope props —
but verify the exact channel `nodus flash` will wrap.

- [ ] **Step 1: Build a test envelope** (existing recipe): `cd ~/workspaceToit/nodus && bash host/build-envelope.sh` → `firmware-esp32.envelope`.

- [ ] **Step 2: Write `/tmp/device.json`**:

```json
{ "wifi":  { "wifi.ssid": "test-ssid", "wifi.password": "test-psk" },
  "porta": { "gateway.host": "192.168.0.175", "gateway.port": 6969 } }
```

- [ ] **Step 3: Flash via BOTH candidate channels and compare** (board on `/dev/ttyUSB0`):
  - (A) firmware tool: `toit tool firmware -e firmware-esp32.envelope flash --config /tmp/device.json --port /dev/ttyUSB0`
  - (B) jag: `jag flash firmware-esp32.envelope --exclude-jaguar --config /tmp/device.json --port /dev/ttyUSB0`
    (if `jag flash` rejects `--config` or the nested object, that is the answer — fall back to A).

- [ ] **Step 4: Observe the node console** (`jag monitor` or the device serial): the supervisor must
  log `polling 192.168.0.175:6969` (provisioned) rather than "gateway address not provisioned".

- [ ] **Step 5: Record the winning channel** in a note and set it as the `flashChannel` used by
  Task 11. Expected per memory: the firmware-tool `--config` path (A). If only A works, `nodus flash`
  assembles the envelope then runs the firmware tool's `flash --config`; if B also works, prefer the
  single `jag flash --config` call.

No commit (HW spike). Capture the transcript in the task report.

---

## Task 10: Envelope fetch + cache keyed by `(chip, sdk)`

**Files:**
- Create: `tool/flash/envelope.go`
- Test: `tool/flash/envelope_test.go`

Generalize `host/build-envelope.sh`'s hardcoded download into a `(chip, sdk)` cache.

- [ ] **Step 1: Write `tool/flash/envelope.go`**

```go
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
```

- [ ] **Step 2: Write `tool/flash/envelope_test.go`** (cache hit + URL, no network)

```go
package flash

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestEnvelopeURL(t *testing.T) {
	got := envelopeURL("esp32", "v2.0.0-alpha.192")
	if !strings.Contains(got, "/v2.0.0-alpha.192/firmware-esp32.envelope.gz") {
		t.Errorf("url = %q", got)
	}
}

func TestEnvelopeCacheDirHonorsEnv(t *testing.T) {
	t.Setenv("NODUS_ENVELOPE_DIR", "/tmp/envcache")
	if got := envelopeCacheDir("v1"); got != filepath.Join("/tmp/envcache", "v1") {
		t.Errorf("dir = %q", got)
	}
}

func TestFetchEnvelopeCacheHit(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("NODUS_ENVELOPE_DIR", dir)
	cached := filepath.Join(dir, "v2.0.0-alpha.192", "firmware-esp32.envelope")
	if err := os.MkdirAll(filepath.Dir(cached), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(cached, []byte("ENV"), 0o600); err != nil {
		t.Fatal(err)
	}
	// nil executor would panic only if a download were attempted; a cache hit must not.
	got, err := FetchEnvelope(nil, "esp32", "v2.0.0-alpha.192")
	if err != nil || got != cached {
		t.Fatalf("cache hit: got (%q,%v), want (%q,nil)", got, err, cached)
	}
}
```

- [ ] **Step 3: Build and test**

Run: `cd ~/workspaceToit/nodus/tool && go test ./flash/...`
Expected: PASS.

- [ ] **Step 4: Commit**

```bash
cd ~/workspaceToit/nodus
git add tool/flash/envelope.go tool/flash/envelope_test.go
git commit -m "feat(tool): (chip,sdk)-keyed envelope fetch+cache"
```

---

## Task 11: device.json provisioning + flash orchestration

**Files:**
- Create: `tool/flash/device.go`, `tool/flash/flash.go`
- Test: `tool/flash/device_test.go`

- [ ] **Step 1: Write `tool/flash/device.go`** — build the provisioning JSON

```go
package flash

import (
	"encoding/json"
	"os"

	"github.com/davidg238/porta/devsdk/provision"
)

// WiFi config keys (mirror jag's wifi group nesting).
const (
	wifiConfigKey = "wifi"
	wifiSSIDKey   = "wifi.ssid"
	wifiPSKKey    = "wifi.password"
)

// DeviceConfig is the firmware.config the flasher injects: a "wifi" group + the
// "porta" group (via devsdk/provision — do NOT hand-roll the porta keys).
func DeviceConfig(ssid, psk string, gw provision.Gateway) map[string]any {
	return map[string]any{
		wifiConfigKey:              map[string]any{wifiSSIDKey: ssid, wifiPSKKey: psk},
		provision.PortaConfigKey:   gw.PortaConfig(),
	}
}

// WriteDeviceConfig marshals DeviceConfig to path (0600).
func WriteDeviceConfig(path, ssid, psk string, gw provision.Gateway) error {
	raw, err := json.MarshalIndent(DeviceConfig(ssid, psk, gw), "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, raw, 0o600)
}
```

- [ ] **Step 2: Write `tool/flash/device_test.go`**

```go
package flash

import (
	"encoding/json"
	"os"
	"testing"

	"github.com/davidg238/porta/devsdk/provision"
)

func TestDeviceConfigShape(t *testing.T) {
	gw, err := provision.ParseGateway("192.168.0.175:6969", 6969)
	if err != nil {
		t.Fatal(err)
	}
	cfg := DeviceConfig("test-ssid", "test-psk", gw)
	porta, ok := cfg["porta"].(map[string]any)
	if !ok || porta["gateway.host"] != "192.168.0.175" || porta["gateway.port"] != 6969 {
		t.Fatalf("porta group = %+v", cfg["porta"])
	}
	wifi, ok := cfg["wifi"].(map[string]any)
	if !ok || wifi["wifi.ssid"] != "test-ssid" || wifi["wifi.password"] != "test-psk" {
		t.Fatalf("wifi group = %+v", cfg["wifi"])
	}
}

func TestWriteDeviceConfigRoundTrips(t *testing.T) {
	gw, _ := provision.ParseGateway("host", 6969)
	path := t.TempDir() + "/device.json"
	if err := WriteDeviceConfig(path, "s", "p", gw); err != nil {
		t.Fatal(err)
	}
	raw, _ := os.ReadFile(path)
	var back map[string]any
	if err := json.Unmarshal(raw, &back); err != nil {
		t.Fatalf("not valid json: %v", err)
	}
	if _, ok := back["porta"]; !ok {
		t.Errorf("missing porta group: %s", raw)
	}
}
```

- [ ] **Step 3: Write `tool/flash/flash.go`** — the orchestration

Use the `flashChannel` decided by the Task 9 spike. The default below assumes the firmware-tool
`flash --config` path (memory's HW-proven channel); if the spike showed `jag flash --config`
works, set `Opts.UseJagFlash=true` to use that single call instead.

```go
package flash

import (
	"fmt"
	"os"
	"path/filepath"

	"github.com/davidg238/porta/devsdk/exec"
	"github.com/davidg238/porta/devsdk/provision"
)

// Opts are the resolved flash inputs.
type Opts struct {
	Port       string
	Chip       string // default esp32
	SDK        string // default = local `toit version`
	SSID       string
	PSK        string
	Gateway    string // host or host:port; defaults port to 6969
	Supervisor string // path to src/supervisor.toit
	UseJagFlash bool  // spike result: true → single `jag flash --config`; false → firmware-tool flash --config
}

// Flash assembles the nodus boot-container envelope, injects WiFi + gateway
// config, and flashes the device over serial. It makes NO porta API call
// (identity arrives on the node's first report). ex narrates each step.
func Flash(ex *exec.Executor, o Opts) error {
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
	fmt.Fprintf(ex Out(), "flashed %s on %s → polls %s:%d after boot\n", o.Chip, o.Port, gw.Host, gw.Port)
	return nil
}

func copyFile(src, dst string) error {
	b, err := os.ReadFile(src)
	if err != nil {
		return err
	}
	return os.WriteFile(dst, b, 0o644)
}
```

  NOTE: `ex Out()` is a placeholder — `exec.Executor` has no exported `Out()` accessor. Use the
  narration that `ex.Run` already prints and drop the final `Fprintf`, OR thread an `io.Writer`
  into `Flash` for the summary line. Prefer threading a writer: change the signature to
  `Flash(ex *exec.Executor, out io.Writer, o Opts)` and `fmt.Fprintf(out, …)`. (Adjust the cmd
  in Task 12 accordingly. Resolve this when writing the code — the test below does not exercise it.)

- [ ] **Step 4: Build and test**

Run: `cd ~/workspaceToit/nodus/tool && go build ./... && go test ./flash/...`
Expected: PASS (`TestDeviceConfigShape`, `TestWriteDeviceConfigRoundTrips`, envelope tests).

- [ ] **Step 5: Commit**

```bash
cd ~/workspaceToit/nodus
git add tool/flash/device.go tool/flash/device_test.go tool/flash/flash.go
git commit -m "feat(tool): flash orchestration + device.json provisioning (wifi + porta groups)"
```

---

## Task 12: `nodus flash` cobra command

**Files:**
- Create: `tool/cli/flash_cmd.go`
- Test: `tool/cli/flash_cmd_test.go`

- [ ] **Step 1: Write `tool/cli/flash_cmd.go`**

```go
package cli

import (
	"github.com/davidg238/nodus/tool/build"
	"github.com/davidg238/nodus/tool/flash"
	"github.com/davidg238/porta/devsdk/exec"
	"github.com/spf13/cobra"
)

func newFlashCmd() *cobra.Command {
	var o flash.Opts
	var verbose bool
	cmd := &cobra.Command{
		Use:   "flash",
		Short: "Flash + provision a blank ESP32 over serial (WiFi + gateway address)",
		RunE: func(cmd *cobra.Command, _ []string) error {
			ex := exec.NewExecutor(newRunner(cmd.OutOrStdout(), verbose), cmd.OutOrStdout(), verbose)
			if o.SDK == "" {
				v, err := build.SDKVersion(ex)
				if err != nil {
					return err
				}
				o.SDK = v
			}
			if o.Chip == "" {
				o.Chip = "esp32"
			}
			if o.Supervisor == "" {
				o.Supervisor = "src/supervisor.toit"
			}
			return flash.Flash(ex, cmd.OutOrStdout(), o) // matches the threaded-writer signature from Task 11 Step 3
		},
	}
	cmd.Flags().StringVar(&o.Port, "port", "/dev/ttyUSB0", "serial port")
	cmd.Flags().StringVar(&o.Chip, "chip", "", "target chip (default esp32)")
	cmd.Flags().StringVar(&o.SDK, "sdk", "", "SDK version (default: local `toit version`)")
	cmd.Flags().StringVar(&o.SSID, "ssid", "", "WiFi SSID")
	cmd.Flags().StringVar(&o.PSK, "psk", "", "WiFi password")
	cmd.Flags().StringVar(&o.Gateway, "gateway", "", "gateway address host[:port] (default port 6969)")
	cmd.Flags().StringVar(&o.Supervisor, "supervisor", "", "supervisor source (default src/supervisor.toit)")
	cmd.Flags().BoolVarP(&verbose, "verbose", "v", false, "stream every underlying tool call")
	cmd.MarkFlagRequired("ssid")
	cmd.MarkFlagRequired("psk")
	cmd.MarkFlagRequired("gateway")
	return cmd
}
```

- [ ] **Step 2: Register it in `root.go`** — add `newFlashCmd(),` to the `root.AddCommand(...)` list.

- [ ] **Step 3: Write `tool/cli/flash_cmd_test.go`**

```go
package cli

import "testing"

func TestNewFlashCmdRegistersFlags(t *testing.T) {
	cmd := newFlashCmd()
	for _, f := range []string{"port", "chip", "sdk", "ssid", "psk", "gateway", "supervisor", "verbose"} {
		if cmd.Flags().Lookup(f) == nil {
			t.Errorf("missing --%s flag", f)
		}
	}
}

func TestRootMountsFlash(t *testing.T) {
	if _, _, err := NewRootCmd().Find([]string{"flash"}); err != nil {
		t.Errorf("root missing flash command: %v", err)
	}
}
```

- [ ] **Step 4: Build, vet, full suite, binary**

Run:
```
cd ~/workspaceToit/nodus/tool && go build ./... && go vet ./... && go test ./... && go build -o /tmp/nodus ./cmd/nodus && /tmp/nodus flash --help
```
Expected: all PASS; `flash --help` shows the flags.

- [ ] **Step 5: Commit**

```bash
cd ~/workspaceToit/nodus
git add tool/cli/flash_cmd.go tool/cli/flash_cmd_test.go tool/cli/root.go
git commit -m "feat(tool): nodus flash command"
```

---

## Task 13: C3 HW acceptance + firmware-companion verification

**Files:** none (HW + verification; record results, do not assert from memory — use
superpowers:verification-before-completion).

- [ ] **Step 1: Confirm the firmware companion is landed** (verify-only — gateway-config merged):
  `grep -rn "gateway_config\|firmware.config" ~/workspaceToit/nodus/src/supervisor.toit` shows the
  `firmware.config["porta"]` read (NOT a hardcoded `GATEWAY-HOST`). If a stale constant remains,
  STOP — that is gateway-config work, already done; investigate before flashing.

- [ ] **Step 2: Flash a blank ESP32** (board on `/dev/ttyUSB0`):
```
/tmp/nodus flash --port /dev/ttyUSB0 --ssid test-ssid --psk test-psk --gateway 192.168.0.175 -v
```
Expected: narrated steps (download/reuse envelope → compile → relocate → install → flash).

- [ ] **Step 3: Verify the node reaches porta.** Start `~/workspaceToit/porta/porta serve` (UDP
  gateway on `:6969`, API on `:6970`). Watch the node console: it joins WiFi and logs
  `polling 192.168.0.175:6969`, then reports. Confirm it appears in `porta device list` /
  `porta scan` with `chip`/`sdk` populated from its first report.

- [ ] **Step 4: Deploy to the freshly flashed node** to close the loop:
```
export PORTA_SERVER=http://localhost:6970
/tmp/nodus run examples/hello/hello.toit -d <node> --lifecycle run-once --trigger boot -v
/tmp/nodus monitor -d <node> --follow
```
Expected: deploy succeeds (identity now known), telemetry tails.

- [ ] **Step 5: Record the full HW transcript** in the task report and update Task 11's
  `flashChannel` default if the spike/HW differed from the assumed firmware-tool `--config` path.

**C3 acceptance:** a blank ESP32 flashed with `nodus flash --port … --ssid … --psk … --gateway
192.168.0.175` boots, joins WiFi, polls `192.168.0.175:6969`, reports, appears with chip/sdk, and
`nodus run` deploys to it.

---

## Out of repo / follow-ups (do NOT do here)

- **porta-side removal (handoff §4):** remove `internal/toolchain/{build,sdk,retain}.go` +
  `internal/portacli/{run,decode,panic}.go` (+ tests), drop `run`/`panic` from porta's root and
  the monitor decode hook, delete porta's `docs/PANIC-REPORTING.md`, reword `docs/PROTOCOL.md`.
  This is **porta-repo work**, sequenced AFTER C2 parity is verified (Task 8 Step 5). Coordinate
  via the porta-repo session — never leave a capability gap.
- nodus-st tool, gw sidecars, watch/dev-loop, chip auto-detect, OTA set-gateway (design §8).

---

## Self-review (done while writing)

- **Spec coverage:** C2 port map (handoff §2 table) — build/sdk/retain (T1), serverURL/deviceFlag
  (T2), decode (T4), panic (T6), monitor (T5), run (T7), root/main (T8) all covered; the un-mapped
  hidden deps (duration T2, format T3) added. C3 (handoff §3): spike (T9), envelope cache (T10),
  device.json+provision+orchestration (T11), command (T12), HW (T13) all covered. Phase-1 nits
  (validate-before-compile + live -v) in T7. PANIC-REPORTING.md move in T8.
- **Not ported (justified):** `resolve.go`/`resolve_test.go` (db-direct, decision #3);
  `store.DataRow`+`toStoreRow` (decision #2); apisrv-backed E2E tests re-hosted on `fakeAPI`
  (decision #5). Neutral verbs (scan/device/log/ping/container) stay on `porta` (handoff §2).
- **Type consistency:** `telemetryReader` defined once (T5), reused by panic (T6);
  `fakeReader`/`fakeDecoder` defined once (T5), reused by panic_test (T6); `fakeAPI` defined T7,
  extended T8; `deployOpts`/`validateDeployOpts`/`runDeploy` consistent across T7; `flash.Opts`
  consistent T11↔T12; `newRunner` (T7) reused by flash cmd (T12).
- **Open item flagged for the implementer:** the `Flash` summary-line writer (T11 Step 3 note) —
  thread an `io.Writer` rather than the placeholder `ex Out()`; T12 already calls the threaded form.
