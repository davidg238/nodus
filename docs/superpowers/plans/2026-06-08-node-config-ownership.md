# Node Config Ownership + `set-mode` Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking. Before writing any Toit, invoke the Toit skills (toit-conventions, toit-exe). Run host suites with `toit tests/<name>_test.toit`; Go tests with `go test ./...` from `tool/`.

**Goal:** Make nodus-cli the sole UI origin of node configuration — a new atomic `set-mode` verb (replacing `set-power-mode` + `set-poll-interval`), a new `set-name` verb, a boot+on-change effective-config echo that porta persists and the CLI polls for convergence, and porta-derived liveness (`offline = 3 × cadence`).

**Architecture:** A node owns its config in NVS and declares it back as a `node_config` echo block on cold boot and after any config change. porta transports the wire vocabulary (PROTOCOL.md) and persists the echo, but originates no config. nodus-cli enqueues config commands through porta's command queue, then polls porta's persisted echo until the node has converged. Power mode is one atomic declaration so it can never partially apply.

**Tech Stack:** Toit (firmware `src/`, host tests `tests/`), Go + cobra (CLI `tool/cli/`), porta Go API/sqlite (separate repo `/home/david/workspaceToit/porta`).

---

## Decisions locked (brainstorm spec `docs/specs/2026-06-08-node-config-ownership-design.md` + this planning session)

- **One combined plan** spanning both repos (porta is a sibling checkout).
- **Hard-remove** `set-power-mode` and `set-poll-interval` — no deprecated aliases (nothing deployed depends on them).
- **Awake windows = two settable knobs**, replacing the two hard-coded constants:
  - `min_awake_s` (the **floor** — was `OBSERVE` 5 s, the no-payload settle window). Default 5.
  - `max_awake_s` (the **ceiling** — was `MAX-AWAKE` 20 s, the run-once payload-wait cap). Default 20.
  - Validator enforces `0 < min_awake_s ≤ max_awake_s`.
- **`nodus run --power-mode` is removed** — deploy (`nodus run`) and config (`nodus mode`) separate cleanly.
- **Duration syntax (CLI only):** `nodus mode` time flags accept **jag-style durations** (`20s`, `5m`, `2h`, or a bare integer = seconds) via the existing `tool/cli/duration.go` `parseDurationSeconds`, matching jag (`--interval 30s`) and the tool's existing `--since`. The **wire/NVS keys keep the `_s` suffix and carry integer seconds** — the CLI converts durations to seconds before enqueueing, so the node and porta need no duration parser.
- **porta tasks** are specified as a precise contract + acceptance tests (Part C), to be code-fleshed in a porta session by whoever owns porta internals.
- **Canonical cadence name = `poll_interval_s`** (control-plane). `health.report_interval` is retired. A deep-sleep node's cadence *is* `max_asleep_s` (stored in NVS as `poll_interval_s`); an always-on node reports `poll_interval_s` directly.

### Per-mode `node_config` echo schema (the wire contract)

```jsonc
// deep-sleep node
"node_config": {
  "mode": "deep-sleep",
  "min_awake_s": 5,
  "max_awake_s": 20,
  "max_asleep_s": 300,   // == the node's NVS poll_interval_s (its cadence)
  "name": "door"         // omitted if the node has no name
}
// always-on node
"node_config": {
  "mode": "always-on",
  "poll_interval_s": 60, // fixed-but-reported in v1
  "name": "vin"          // omitted if unnamed
}
```

`max_offline` is **never** on the wire — porta derives it. The block is emitted **only** on cold boot (empty inventory) and after any config change; steady-state reports omit it.

---

## File structure

**nodus firmware (Toit):**
- Create `src/node_config.toit` — pure module: canonical NVS keys + defaults, awake-window resolver, `set-mode` validate/apply, `set-name` apply, `node_config` echo builder.
- Modify `src/node_command.toit` — drop `set-poll-interval`/`set-power-mode`; add `set-mode`/`set-name` decode accessors.
- Modify `src/report.toit` — drop `report_interval`; add optional `node_config` block.
- Modify `src/supervisor.toit` — read awake windows from NVS; apply `set-mode`/`set-name`; emit echo on cold/on-change; drop the retired constants.
- Create `tests/node_config_test.toit`; modify `tests/node_command_test.toit`, `tests/report_test.toit`.

**nodus CLI (Go):**
- Create `tool/cli/converge.go` — shared convergence-poll helper.
- Create `tool/cli/mode.go` — `nodus mode`.
- Create `tool/cli/rename.go` — `nodus rename`.
- Modify `tool/cli/run.go`, `tool/cli/run_test.go` — remove `--power-mode`.
- Modify `tool/cli/root.go` — register the two new commands.
- Create `tool/cli/mode_test.go`, `tool/cli/rename_test.go`, `tool/cli/converge_test.go`.

**porta (separate repo):** `docs/PROTOCOL.md`, report-ingest, sqlite persistence, `GET /api/nodes/{sel}`, `devsdk/apiclient`, liveness derivation, UI/CLI config-origination removal (Part C).

---

# Part A — nodus firmware (Toit)

## Task A1: `src/node_config.toit` — pure config module

**Files:**
- Create: `src/node_config.toit`
- Test: `tests/node_config_test.toit`

This module owns the canonical NVS keys and all *pure* config logic (resolver, validator, applier, echo builder) so it is fully host-testable without a device. The supervisor calls it.

- [ ] **Step 1: Write the failing test**

Create `tests/node_config_test.toit`:

```toit
// tests/node_config_test.toit — pure config logic: awake-window resolver,
// set-mode validation, node_config echo builder.
import expect show *
import nodus.node_config show *

main:
  test-resolve-awake-windows
  test-validate-set-mode
  test-build-node-config

test-resolve-awake-windows:
  // Unprovisioned (nulls) → today's defaults.
  d := resolve-awake-windows null null
  expect-equals 5 d.min-s
  expect-equals 20 d.max-s
  // Provisioned values pass through.
  p := resolve-awake-windows 3 30
  expect-equals 3 p.min-s
  expect-equals 30 p.max-s
  // Floor never exceeds the ceiling: a too-large min is clamped down.
  c := resolve-awake-windows 50 10
  expect-equals 10 c.min-s
  expect-equals 10 c.max-s

test-validate-set-mode:
  // always-on: mode only, always valid.
  expect-null (validate-set-mode {"mode": "always-on"})
  // deep-sleep: requires positive max_awake_s + max_asleep_s.
  expect-null (validate-set-mode {"mode": "deep-sleep", "max_awake_s": 20, "max_asleep_s": 300})
  // optional min_awake_s, must be <= max_awake_s.
  expect-null (validate-set-mode {"mode": "deep-sleep", "min_awake_s": 5, "max_awake_s": 20, "max_asleep_s": 300})
  expect-not-null (validate-set-mode {"mode": "deep-sleep", "min_awake_s": 25, "max_awake_s": 20, "max_asleep_s": 300})
  expect-not-null (validate-set-mode {"mode": "deep-sleep", "max_awake_s": 0, "max_asleep_s": 300})
  expect-not-null (validate-set-mode {"mode": "deep-sleep", "max_awake_s": 20})  // missing max_asleep_s
  expect-not-null (validate-set-mode {"mode": "turbo"})  // unknown mode

test-build-node-config:
  ds := build-node-config --mode="deep-sleep" --poll-interval-s=300 --min-awake-s=5 --max-awake-s=20 --name="door"
  expect-equals "deep-sleep" ds["mode"]
  expect-equals 5 ds["min_awake_s"]
  expect-equals 20 ds["max_awake_s"]
  expect-equals 300 ds["max_asleep_s"]   // cadence echoed as max_asleep_s
  expect-not (ds.contains "poll_interval_s")
  expect-equals "door" ds["name"]

  ao := build-node-config --mode="always-on" --poll-interval-s=60 --min-awake-s=5 --max-awake-s=20 --name=null
  expect-equals "always-on" ao["mode"]
  expect-equals 60 ao["poll_interval_s"]
  expect-not (ao.contains "max_asleep_s")
  expect-not (ao.contains "max_awake_s")
  expect-not (ao.contains "name")        // unnamed → key omitted
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `toit tests/node_config_test.toit`
Expected: FAIL — `node_config` module / symbols not found.

- [ ] **Step 3: Write the implementation**

Create `src/node_config.toit`:

```toit
// src/node_config.toit — the node's owned configuration surface: canonical NVS
// keys, the awake-window resolver, atomic set-mode validate/apply, set-name
// apply, and the effective-config echo builder. All logic here is pure (takes
// plain values / a Bucket) so it is host-testable; the supervisor wires it in.
import system.storage

// --- canonical NVS keys (the BUCKET-NAME flash bucket the supervisor opens) ---
POWER-MODE-KEY    ::= "power_mode"
POLL-INTERVAL-KEY ::= "poll_interval_s"   // canonical control-plane cadence
MIN-AWAKE-KEY     ::= "min_awake_s"
MAX-AWAKE-KEY     ::= "max_awake_s"
NAME-KEY          ::= "name"

POWER-MODE-DEEP-SLEEP ::= "deep-sleep"
POWER-MODE-ALWAYS-ON  ::= "always-on"

DEFAULT-MIN-AWAKE-S ::= 5
DEFAULT-MAX-AWAKE-S ::= 20

/** The resolved deep-sleep awake window: a $min-s settle floor and a $max-s cap. */
class AwakeWindows:
  min-s/int
  max-s/int
  constructor .min-s .max-s

/**
Resolves the deep-sleep awake windows from optionally-absent NVS values.
  $min-raw/$max-raw are the stored knobs (null when unprovisioned → today's
  defaults). The floor is clamped to never exceed the ceiling.
*/
resolve-awake-windows min-raw/int? max-raw/int? -> AwakeWindows:
  min-s := min-raw or DEFAULT-MIN-AWAKE-S
  max-s := max-raw or DEFAULT-MAX-AWAKE-S
  if min-s > max-s: min-s = max-s
  return AwakeWindows min-s max-s

/**
Validates a $args map for the atomic `set-mode` command. Returns null when the
  whole command is acceptable, else a human-readable rejection reason. Atomic:
  a deep-sleep command is accepted only if every field is present and valid, so
  the node never half-applies.
*/
validate-set-mode args/Map -> string?:
  mode := args.get "mode"
  if mode == POWER-MODE-ALWAYS-ON: return null   // no settable knobs in v1
  if mode != POWER-MODE-DEEP-SLEEP: return "unknown mode: $mode"
  max-asleep := args.get "max_asleep_s"
  if max-asleep is not int or max-asleep <= 0: return "max_asleep_s must be a positive int"
  max-awake := args.get "max_awake_s"
  if max-awake is not int or max-awake <= 0: return "max_awake_s must be a positive int"
  min-awake := args.get "min_awake_s"
  if min-awake != null:
    if min-awake is not int or min-awake <= 0: return "min_awake_s must be a positive int"
    if min-awake > max-awake: return "min_awake_s must be <= max_awake_s"
  return null

/**
Applies a validated $args `set-mode` to $bucket (NVS). Precondition:
  `validate-set-mode args == null`. A deep-sleep node's cadence is its
  max_asleep_s, stored canonically as $POLL-INTERVAL-KEY.
*/
apply-set-mode bucket/storage.Bucket args/Map -> none:
  mode := args["mode"]
  bucket[POWER-MODE-KEY] = mode
  if mode == POWER-MODE-DEEP-SLEEP:
    bucket[MAX-AWAKE-KEY] = args["max_awake_s"]
    bucket[POLL-INTERVAL-KEY] = args["max_asleep_s"]
    min-awake := args.get "min_awake_s"
    if min-awake != null: bucket[MIN-AWAKE-KEY] = min-awake
  // always-on: poll_interval_s stays fixed (reported, not settable in v1).

/** Applies a `set-name` to $bucket. */
apply-set-name bucket/storage.Bucket name/string -> none:
  bucket[NAME-KEY] = name

/**
Builds the effective-config echo block for the report. Per-mode schema: a
  deep-sleep node echoes its awake windows + max_asleep_s; an always-on node
  echoes poll_interval_s. $name is omitted when null (unnamed node).
*/
build-node-config --mode/string --poll-interval-s/int --min-awake-s/int --max-awake-s/int --name/string? -> Map:
  cfg/Map := ?
  if mode == POWER-MODE-ALWAYS-ON:
    cfg = {"mode": mode, "poll_interval_s": poll-interval-s}
  else:
    cfg = {
      "mode": mode,
      "min_awake_s": min-awake-s,
      "max_awake_s": max-awake-s,
      "max_asleep_s": poll-interval-s,
    }
  if name != null: cfg["name"] = name
  return cfg
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `toit tests/node_config_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/node_config.toit tests/node_config_test.toit
git commit -m "feat(node-config): pure config module — awake resolver, set-mode validate/apply, echo builder"
```

---

## Task A2: `src/node_command.toit` — retire old verbs, add `set-mode`/`set-name`

**Files:**
- Modify: `src/node_command.toit:6-39`
- Test: `tests/node_command_test.toit:37-83`

- [ ] **Step 1: Update the failing test**

In `tests/node_command_test.toit`, replace the `set-poll-interval` block (lines ~37-39) and the `set-power-mode` block (lines ~55-65, 83) with `set-mode`/`set-name` assertions:

```toit
  // set-mode does not touch the goal; it exposes mode + its args map.
  sm := NodeCommand.decode "{\"verb\":\"set-mode\",\"mode\":\"deep-sleep\",\"max_awake_s\":20,\"max_asleep_s\":300}".to-byte-array
  expect sm.is-set-mode
  expect-equals "deep-sleep" sm.mode
  expect-equals 300 sm.args["max_asleep_s"]

  // set-name carries the node's new name.
  sn := NodeCommand.decode "{\"verb\":\"set-name\",\"name\":\"door\"}".to-byte-array
  expect sn.is-set-name
  expect-equals "door" sn.name
```

And in the reboot/forward assertions, replace `expect-not reboot.is-set-power-mode` / `expect-not reboot.is-set-poll` / `expect-not fwd.is-set-poll` with:

```toit
  expect-not reboot.is-set-mode
  expect-not reboot.is-set-name
  expect-not fwd.is-set-mode
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `toit tests/node_command_test.toit`
Expected: FAIL — `is-set-mode` / `is-set-name` undefined; `is-set-poll`/`is-set-power-mode` removed.

- [ ] **Step 3: Edit the implementation**

In `src/node_command.toit`, replace the verb constants (lines 6-12):

```toit
VERB-RUN ::= "run"
VERB-STOP ::= "stop"
VERB-SET-FORWARD ::= "set-forward"
VERB-SET ::= "set"
VERB-SET-MODE ::= "set-mode"
VERB-SET-NAME ::= "set-name"
VERB-REBOOT ::= "reboot"
```

Replace the accessor block (lines 27-39) — drop `interval-s`, `is-set-poll`, `is-set-power-mode`; add `is-set-mode`, `is-set-name`:

```toit
  name -> string?: return args.get "name"
  crc -> int?: return args.get "crc"
  size -> int?: return args.get "size"
  is-set-forward -> bool: return verb == VERB-SET-FORWARD
  is-set -> bool: return verb == VERB-SET
  is-set-mode -> bool: return verb == VERB-SET-MODE
  is-set-name -> bool: return verb == VERB-SET-NAME
  is-reboot -> bool: return verb == VERB-REBOOT
  app -> string?: return args.get "app"
  config-key -> string?: return args.get "key"
  config-value -> any: return args.get "value"
  mode -> string?: return args.get "mode"
```

Update the doc comment on `apply-to-goal` (line 44) to drop the `set-poll-interval` mention:

```toit
  its app; a stop removes it; config verbs (set, set-mode, set-name, set-forward) do not affect the app set.
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `toit tests/node_command_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/node_command.toit tests/node_command_test.toit
git commit -m "feat(node-command): replace set-poll-interval/set-power-mode with atomic set-mode + set-name"
```

---

## Task A3: `src/report.toit` — drop `report_interval`, add `node_config` block

**Files:**
- Modify: `src/report.toit`
- Test: `tests/report_test.toit`

- [ ] **Step 1: Update the failing test**

In `tests/report_test.toit`, every `build-report` call drops `--report-interval=N`; the cadence-assertion test becomes a `node_config`-echo test. Replace the four call sites (lines 18, 41, 50-56, 66) to remove `--report-interval`, and replace the `report_interval` assertions (lines 28-30, 47) with:

```toit
  // No report_interval in health anymore (retired in favour of the node_config echo).
  expect-not (obj["health"].contains "report_interval")
  // node_config is omitted unless explicitly built (boot/on-change only).
  expect-not (obj.contains "node_config")
```

Add one new test asserting the block is included when passed:

```toit
test-node-config-echo:
  inv := Inventory.empty
  cfg := {"mode": "always-on", "poll_interval_s": 60, "name": "vin"}
  body := build-report inv --uptime-us=0 --wakes=1 --reset="power-on" --reset-code=1 --node-config=cfg
  obj := json.decode body
  expect-equals cfg obj["node_config"]
```

(Call `test-node-config-echo` from `main`.)

- [ ] **Step 2: Run the test to verify it fails**

Run: `toit tests/report_test.toit`
Expected: FAIL — `build-report` still requires `--report-interval`; `--node-config` unknown.

- [ ] **Step 3: Edit the implementation**

In `src/report.toit`, change the `build-report` signature: drop `--report-interval/int`, add `--node-config/Map?=null`. Remove `report_interval` from the health map and append `node_config` only when present. Update the doc comment's JSON-shape line accordingly.

```toit
build-report inventory/Inventory --config/Map={:} --uptime-us/int --wakes/int --reset/string --reset-code/int --node-config/Map?=null -> ByteArray:
  apps := {:}
  inventory.apps.do: | name/string a/InstalledApp |
    apps[name] = {
      "crc": a.crc,
      "runlevel": a.runlevel,
      "lifecycle": a.lifecycle,
      "triggers": a.triggers.to-map,
    }
  obj := {
    "apps": apps,
    "config": config,
    "health": {"uptime_us": uptime-us, "wakes": wakes, "reset": reset, "reset_code": reset-code},
    "chip": system.architecture,
    "sdk": system.vm-sdk-version,
  }
  if node-config != null: obj["node_config"] = node-config
  return json.encode obj
```

Update the doc comment block above it: change the shape line to `..."health":{uptime_us,wakes,reset,reset_code}, "node_config":{...}(boot/on-change only), "chip":..., "sdk":...` and replace the `$report-interval` paragraph with a `$node-config` one: *"$node-config is the effective-config echo block (see node_config.toit), included only on cold boot and after a config change so the gateway can persist + display it and derive liveness; null (omitted) on steady-state reports."*

- [ ] **Step 4: Run the test to verify it passes**

Run: `toit tests/report_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/report.toit tests/report_test.toit
git commit -m "feat(report): retire health.report_interval; add node_config echo block"
```

---

## Task A4: `src/supervisor.toit` — wire it all in

**Files:**
- Modify: `src/supervisor.toit` (constants ~42-44; the `main` deep-sleep branch ~144-172; `poll-and-reconcile` ~204-275; the `run-always-on` poll call ~377)

This task is supervisor glue — host-untestable in isolation (it touches flash/esp32/radio), so it is verified by `toit -c src/supervisor.toit` compiling clean plus the unit-tested modules it calls. Keep edits minimal and faithful to the surrounding style.

- [ ] **Step 1: Add the import and drop the retired constants**

At the top of `src/supervisor.toit`, add to the existing imports:

```toit
import .node_config show *
```

Remove the now-unused `OBSERVE` (line 42) and `MAX-AWAKE` (line 44) constants, and the local `POLL-INTERVAL-KEY` / `POWER-MODE-KEY` / `POWER-MODE-DEEP-SLEEP` / `POWER-MODE-ALWAYS-ON` definitions (lines ~85-88) — they now live in `node_config.toit` and arrive via the wildcard import. Leave `DEFAULT-POLL-S` and `REPORT-INTERVAL-S` referencing untouched except as noted below.

- [ ] **Step 2: Read awake windows from NVS in the deep-sleep branch**

Replace the `main` deep-sleep settle/cap block (lines ~147-160). Resolve the windows once, then use them:

```toit
  windows := resolve-awake-windows (bucket.get MIN-AWAKE-KEY) (bucket.get MAX-AWAKE-KEY)
  if run-once-handles.is-empty:
    // No run-once payloads to await: settle for the provisioned floor.
    print "supervisor: observing for $(windows.min-s)s"
    sleep (Duration --s=windows.min-s)
  else:
    print "supervisor: waiting on $(run-once-handles.size) run-once payload(s) (cap $(windows.max-s)s)"
    e := catch:
      with-timeout (Duration --s=windows.max-s):
        run-once-handles.do: | c/containers.Container | c.wait
    if e:
      print "supervisor: payload cap hit after $(windows.max-s)s ($e) — proceeding to sleep"
    else:
      print "supervisor: run-once payload(s) finished; proceeding to sleep"
```

- [ ] **Step 3: Apply `set-mode`/`set-name` and track config change in the command loop**

In `poll-and-reconcile`, add a `--cold/bool` parameter to the signature and a `config-changed` flag before the drain loop:

```toit
poll-and-reconcile bucket/storage.Bucket inventory/Inventory id/string poll-interval-s/int store/ScheduleStore gw/GatewayConfig --cold/bool -> int:
```

Just before `while true:` (line ~215) add:

```toit
    config-changed := false
```

Replace the `is-set-poll` (lines 224-227) and `is-set-power-mode` (lines 232-235) branches with:

```toit
      else if command.is-set-mode:
        err := validate-set-mode command.args
        if err != null:
          print "supervisor: rejected set-mode ($err)"
        else:
          apply-set-mode bucket command.args
          poll-interval-s = bucket.get POLL-INTERVAL-KEY --if-absent=: poll-interval-s
          config-changed = true
          print "supervisor: mode set to $(command.mode)"
      else if command.is-set-name:
        apply-set-name bucket command.name
        config-changed = true
        print "supervisor: name set to $(command.name)"
```

- [ ] **Step 4: Build + attach the echo when cold or changed**

Replace the report-cadence block (lines ~270-275) — drop the `report-interval` computation, build the echo conditionally:

```toit
    power-mode := bucket.get POWER-MODE-KEY --if-absent=: POWER-MODE-DEEP-SLEEP
    node-config/Map? := null
    if cold or config-changed:
      windows := resolve-awake-windows (bucket.get MIN-AWAKE-KEY) (bucket.get MAX-AWAKE-KEY)
      node-config = build-node-config
          --mode=power-mode
          --poll-interval-s=poll-interval-s
          --min-awake-s=windows.min-s
          --max-awake-s=windows.max-s
          --name=(bucket.get NAME-KEY)
    body := build-report inventory --config=(load-config bucket) --uptime-us=clock-us --wakes=store.wakes --reset=reset --reset-code=reset-code --node-config=node-config
```

- [ ] **Step 5: Thread `cold` through both call sites**

In `main`, update the cold-boot poll call (line ~136):

```toit
      poll-interval-s = poll-and-reconcile bucket inventory id poll-interval-s store gw --cold=cold
```

In `run-always-on` (the internal re-poll loop, line ~377), the node has already booted and echoed, so subsequent polls are not cold:

```toit
        poll-interval-s = poll-and-reconcile bucket inventory id poll-interval-s store gw --cold=false
```

If `REPORT-INTERVAL-S` is now referenced only by the deleted cadence computation, remove its definition too; otherwise leave it.

- [ ] **Step 6: Compile-check the whole library**

Run: `toit -c src/supervisor.toit`
Expected: compiles with no errors (all referenced symbols resolve from `node_config.toit`).

Then re-run the touched suites:
Run: `toit tests/node_config_test.toit && toit tests/node_command_test.toit && toit tests/report_test.toit`
Expected: all PASS.

- [ ] **Step 7: Commit**

```bash
git add src/supervisor.toit
git commit -m "feat(supervisor): NVS awake windows; apply set-mode/set-name; emit node_config echo on cold/on-change"
```

---

# Part B — nodus CLI (Go, `tool/`)

## Task B1: `tool/cli/converge.go` — shared convergence poll

**Files:**
- Create: `tool/cli/converge.go`
- Test: `tool/cli/converge_test.go`

Config changes confirm by default: enqueue, then poll porta's persisted `node_config` (exposed via `NodeDetail`) until it matches what we asked for, or time out. Depends on porta Part C (P3) exposing `NodeConfig` on `NodeDetailResp`.

- [ ] **Step 1: Write the failing test**

Create `tool/cli/converge_test.go`. Use a fake that returns a not-yet-converged detail on the first call and a converged one after:

```go
package cli

import (
	"bytes"
	"testing"

	"github.com/davidg238/porta/devsdk/apiclient"
)

type fakeDetailer struct {
	calls   int
	flipAt  int
	want    map[string]any
	current map[string]any
}

func (f *fakeDetailer) NodeDetail(sel string) (*apiclient.NodeDetailResp, error) {
	f.calls++
	cfg := f.current
	if f.calls >= f.flipAt {
		cfg = f.want
	}
	return &apiclient.NodeDetailResp{NodeConfig: cfg}, nil
}

func TestWaitConvergeMatches(t *testing.T) {
	f := &fakeDetailer{flipAt: 3, want: map[string]any{"mode": "always-on", "poll_interval_s": float64(60)}, current: map[string]any{"mode": "deep-sleep"}}
	var out bytes.Buffer
	err := waitConverge(&out, f, "vin", map[string]any{"mode": "always-on"}, 5, 0)
	if err != nil {
		t.Fatalf("expected convergence, got %v", err)
	}
	if f.calls < 3 {
		t.Fatalf("expected to poll until flip, calls=%d", f.calls)
	}
}

func TestWaitConvergeTimesOut(t *testing.T) {
	f := &fakeDetailer{flipAt: 999, want: map[string]any{}, current: map[string]any{"mode": "deep-sleep"}}
	var out bytes.Buffer
	err := waitConverge(&out, f, "door", map[string]any{"mode": "always-on"}, 2, 0)
	if err == nil {
		t.Fatal("expected timeout error")
	}
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `cd tool && go test ./cli/ -run TestWaitConverge`
Expected: FAIL — `waitConverge` / `detailer` undefined (and `NodeConfig` field absent until P3).

- [ ] **Step 3: Write the implementation**

Create `tool/cli/converge.go`:

```go
package cli

import (
	"fmt"
	"io"
	"time"

	"github.com/davidg238/porta/devsdk/apiclient"
)

// detailer is the slice of the porta API client the convergence poll needs;
// an interface so tests can fake it.
type detailer interface {
	NodeDetail(sel string) (*apiclient.NodeDetailResp, error)
}

// waitConverge polls sel's persisted node_config until every key in want
// matches, or attempts is exhausted. delay is the inter-poll sleep (0 in tests).
// The node echoes its config only on boot/on-change, so a config command may
// take up to one cadence to reflect — hence the patient poll.
func waitConverge(out io.Writer, c detailer, sel string, want map[string]any, attempts int, delay time.Duration) error {
	for i := 0; i < attempts; i++ {
		d, err := c.NodeDetail(sel)
		if err == nil && configMatches(d.NodeConfig, want) {
			fmt.Fprintln(out, "converged ✓")
			return nil
		}
		if delay > 0 {
			time.Sleep(delay)
		}
	}
	return fmt.Errorf("not converged — node may be asleep; will apply on next poll")
}

// configMatches reports whether got contains every key in want with an equal
// value (JSON-decoded numbers compare as float64 on both sides).
func configMatches(got, want map[string]any) bool {
	if got == nil {
		return false
	}
	for k, wv := range want {
		gv, ok := got[k]
		if !ok || fmt.Sprintf("%v", gv) != fmt.Sprintf("%v", wv) {
			return false
		}
	}
	return true
}
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `cd tool && go test ./cli/ -run TestWaitConverge`
Expected: PASS (requires P3's `NodeConfig` field; if porta isn't yet built, this task blocks on P3 — see Cross-repo sequencing).

- [ ] **Step 5: Commit**

```bash
git add tool/cli/converge.go tool/cli/converge_test.go
git commit -m "feat(cli): shared convergence-poll helper for config commands"
```

---

## Task B2: `tool/cli/mode.go` — `nodus mode`

**Files:**
- Create: `tool/cli/mode.go`
- Test: `tool/cli/mode_test.go`

- [ ] **Step 1: Write the failing test**

Create `tool/cli/mode_test.go` (mirror `run_test.go`'s fake-API pattern — reuse its `fakeAPI` if exported in the test package, else a local fake that records `Command` calls):

```go
package cli

import "testing"

func TestBuildSetModeArgs(t *testing.T) {
	// always-on: mode only.
	a, err := buildSetModeArgs("always-on", 0, 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	if a["mode"] != "always-on" || len(a) != 1 {
		t.Fatalf("always-on args = %+v", a)
	}
	// deep-sleep: requires max-awake + max-asleep; min-awake optional.
	d, err := buildSetModeArgs("deep-sleep", 5, 20, 300)
	if err != nil {
		t.Fatal(err)
	}
	if d["mode"] != "deep-sleep" || d["min_awake_s"] != 5 || d["max_awake_s"] != 20 || d["max_asleep_s"] != 300 {
		t.Fatalf("deep-sleep args = %+v", d)
	}
	// deep-sleep missing the required caps → error.
	if _, err := buildSetModeArgs("deep-sleep", 0, 0, 0); err == nil {
		t.Fatal("expected error for deep-sleep without max-awake/max-asleep")
	}
	// min > max → error (mirror the firmware validator).
	if _, err := buildSetModeArgs("deep-sleep", 30, 20, 300); err == nil {
		t.Fatal("expected error for min_awake_s > max_awake_s")
	}
	// unknown mode → error.
	if _, err := buildSetModeArgs("turbo", 0, 0, 0); err == nil {
		t.Fatal("expected error for unknown mode")
	}
}

func TestParseOptDurationSeconds(t *testing.T) {
	if z, err := parseOptDurationSeconds(""); err != nil || z != 0 {
		t.Fatalf("empty → %d, %v (want 0, nil)", z, err)
	}
	if s, err := parseOptDurationSeconds("5m"); err != nil || s != 300 {
		t.Fatalf("5m → %d, %v (want 300)", s, err)
	}
	if s, err := parseOptDurationSeconds("2h"); err != nil || s != 7200 {
		t.Fatalf("2h → %d, %v (want 7200)", s, err)
	}
	if s, err := parseOptDurationSeconds("20"); err != nil || s != 20 {
		t.Fatalf("bare 20 → %d, %v (want 20 seconds)", s, err)
	}
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `cd tool && go test ./cli/ -run TestBuildSetModeArgs`
Expected: FAIL — `buildSetModeArgs` undefined.

- [ ] **Step 3: Write the implementation**

Create `tool/cli/mode.go`:

```go
package cli

import (
	"fmt"
	"time"

	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/spf13/cobra"
)

// buildSetModeArgs assembles + validates the set-mode wire args client-side
// (fail fast before enqueueing; the node re-validates authoritatively). minAwake
// of 0 means "unset" → omitted so the node applies its default.
func buildSetModeArgs(mode string, minAwake, maxAwake, maxAsleep int) (map[string]any, error) {
	switch mode {
	case "always-on":
		return map[string]any{"mode": "always-on"}, nil
	case "deep-sleep":
		if maxAwake <= 0 || maxAsleep <= 0 {
			return nil, fmt.Errorf("deep-sleep requires --max-awake and --max-asleep (positive seconds)")
		}
		args := map[string]any{"mode": "deep-sleep", "max_awake_s": maxAwake, "max_asleep_s": maxAsleep}
		if minAwake > 0 {
			if minAwake > maxAwake {
				return nil, fmt.Errorf("--min-awake (%d) must be <= --max-awake (%d)", minAwake, maxAwake)
			}
			args["min_awake_s"] = minAwake
		}
		return args, nil
	default:
		return nil, fmt.Errorf("invalid mode %q (expected always-on or deep-sleep)", mode)
	}
}

// parseOptDurationSeconds parses an optional jag-style duration flag; "" → 0
// (unset, so the node applies its default). Add this next to parseDurationSeconds
// in tool/cli/duration.go.
func parseOptDurationSeconds(s string) (int64, error) {
	if s == "" {
		return 0, nil
	}
	return parseDurationSeconds(s)
}

func newModeCmd() *cobra.Command {
	var device, minAwake, maxAwake, maxAsleep string
	cmd := &cobra.Command{
		Use:   "mode <always-on|deep-sleep>",
		Short: "Set a node's power mode (atomic; confirms convergence)",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			mn, err := parseOptDurationSeconds(minAwake)
			if err != nil {
				return fmt.Errorf("--min-awake: %w", err)
			}
			mx, err := parseOptDurationSeconds(maxAwake)
			if err != nil {
				return fmt.Errorf("--max-awake: %w", err)
			}
			as, err := parseOptDurationSeconds(maxAsleep)
			if err != nil {
				return fmt.Errorf("--max-asleep: %w", err)
			}
			modeArgs, err := buildSetModeArgs(args[0], int(mn), int(mx), int(as))
			if err != nil {
				return err
			}
			c := apiclient.New(serverURL())
			id, _, err := c.Command(device, "set-mode", modeArgs)
			if err != nil {
				return err
			}
			fmt.Fprintf(cmd.OutOrStdout(), "%s: enqueued set-mode %s (command #%d)\n", device, args[0], id)
			// Confirm convergence: poll until porta reflects mode (and cadence).
			return waitConverge(cmd.OutOrStdout(), c, device, map[string]any{"mode": args[0]}, 30, 2*time.Second)
		},
	}
	deviceFlag(cmd, &device)
	cmd.Flags().StringVar(&minAwake, "min-awake", "", "deep-sleep settle floor, jag-style duration (e.g. 5s; node default 5s)")
	cmd.Flags().StringVar(&maxAwake, "max-awake", "", "deep-sleep awake ceiling, jag-style duration (e.g. 20s; required for deep-sleep)")
	cmd.Flags().StringVar(&maxAsleep, "max-asleep", "", "deep-sleep cadence, jag-style duration (e.g. 5m, 2h; required for deep-sleep)")
	return cmd
}
```

`buildSetModeArgs` stays integer-seconds (pure + unit-tested); the duration parsing happens at the flag layer, mirroring how `monitor`/`panic` handle `--since`. The CLI example in the spec becomes `nodus mode deep-sleep -d door --max-awake 5s --max-asleep 5m`.

- [ ] **Step 4: Run the test to verify it passes**

Run: `cd tool && go test ./cli/ -run TestBuildSetModeArgs`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add tool/cli/mode.go tool/cli/mode_test.go
git commit -m "feat(cli): nodus mode — atomic set-mode with convergence confirm"
```

---

## Task B3: `tool/cli/rename.go` — `nodus rename`

**Files:**
- Create: `tool/cli/rename.go`
- Test: `tool/cli/rename_test.go`

- [ ] **Step 1: Write the failing test**

Create `tool/cli/rename_test.go`:

```go
package cli

import "testing"

func TestRenameRequiresName(t *testing.T) {
	cmd := newRenameCmd()
	cmd.SetArgs([]string{"--device", "door"}) // no --name
	if err := cmd.Execute(); err == nil {
		t.Fatal("expected error when --name is missing")
	}
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `cd tool && go test ./cli/ -run TestRenameRequiresName`
Expected: FAIL — `newRenameCmd` undefined.

- [ ] **Step 3: Write the implementation**

Create `tool/cli/rename.go`:

```go
package cli

import (
	"fmt"
	"time"

	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/spf13/cobra"
)

func newRenameCmd() *cobra.Command {
	var device, name string
	cmd := &cobra.Command{
		Use:   "rename",
		Short: "Set a node's name (node-owned; porta mirrors it)",
		RunE: func(cmd *cobra.Command, args []string) error {
			c := apiclient.New(serverURL())
			id, _, err := c.Command(device, "set-name", map[string]any{"name": name})
			if err != nil {
				return err
			}
			fmt.Fprintf(cmd.OutOrStdout(), "%s: enqueued set-name %q (command #%d)\n", device, name, id)
			return waitConverge(cmd.OutOrStdout(), c, device, map[string]any{"name": name}, 30, 2*time.Second)
		},
	}
	deviceFlag(cmd, &device)
	cmd.Flags().StringVar(&name, "name", "", "new node name")
	cmd.MarkFlagRequired("name")
	return cmd
}
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `cd tool && go test ./cli/ -run TestRenameRequiresName`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add tool/cli/rename.go tool/cli/rename_test.go
git commit -m "feat(cli): nodus rename — set-name with convergence confirm"
```

---

## Task B4: `tool/cli/run.go` — remove `--power-mode`

**Files:**
- Modify: `tool/cli/run.go:18-25,49-53,66-70,129`
- Modify: `tool/cli/run_test.go:106-123,167,175,187`

- [ ] **Step 1: Update the failing test**

In `tool/cli/run_test.go`: delete `TestRunDeploySetsPowerMode` (lines ~106-123) and the `validateDeployOpts` power-mode cases (lines ~175, 187). In the flag-presence test (line ~167) remove `"power-mode"` from the expected-flags slice.

- [ ] **Step 2: Run the test to verify it fails (build break)**

Run: `cd tool && go test ./cli/ -run TestRun`
Expected: FAIL to compile — `deployOpts.PowerMode` still referenced by `run.go`.

- [ ] **Step 3: Edit `run.go`**

Remove the `PowerMode` field from `deployOpts` (line 25). In `runDeploy`, delete the post-deploy power-mode block (lines 49-53). In `validateDeployOpts`, delete the power-mode `switch` (lines 66-70). Remove the `--power-mode` flag registration (line 129). The `set-power-mode` verb no longer exists; power mode is set via `nodus mode`.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd tool && go test ./cli/`
Expected: PASS (whole cli package).

- [ ] **Step 5: Commit**

```bash
git add tool/cli/run.go tool/cli/run_test.go
git commit -m "refactor(cli): drop run --power-mode (config moves to nodus mode)"
```

---

## Task B5: `tool/cli/root.go` — register the new commands

**Files:**
- Modify: `tool/cli/root.go:28-36`
- Test: `tool/cli/root_test.go`

- [ ] **Step 1: Add the failing assertion**

In `tool/cli/root_test.go`, extend the command-presence test to require `mode` and `rename` subcommands (follow the existing pattern that walks `NewRootCmd().Commands()`).

- [ ] **Step 2: Run the test to verify it fails**

Run: `cd tool && go test ./cli/ -run TestRoot`
Expected: FAIL — `mode`/`rename` not registered.

- [ ] **Step 3: Edit `root.go`**

Add to the `root.AddCommand(...)` list:

```toit
		newModeCmd(),
		newRenameCmd(),
```

(Place after `newRunCmd()` to keep config verbs near deploy.)

- [ ] **Step 4: Run the full CLI suite**

Run: `cd tool && go build ./... && go test ./...`
Expected: PASS, builds clean.

- [ ] **Step 5: Commit**

```bash
git add tool/cli/root.go tool/cli/root_test.go
git commit -m "feat(cli): register nodus mode + nodus rename"
```

---

# Part C — porta (separate repo: `/home/david/workspaceToit/porta`)

Specified as a contract + acceptance tests; code-fleshed in a porta session by the porta owner (portaClaude). The wire shapes are fixed by Part A. Coordinate the exact JSON keys against `src/node_config.toit` before merge.

## Task P1: PROTOCOL.md — define the new vocabulary

- Add `set-mode` (atomic): `{mode:"deep-sleep", max_awake_s, max_asleep_s, min_awake_s?}` | `{mode:"always-on"}`. Document atomic apply (whole-or-reject).
- Add `set-name`: `{name}` — node-owned, porta mirrors.
- **Retire** `set-power-mode` and `set-poll-interval` (remove from the command vocabulary).
- Document the `node_config` echo block + per-mode schema (the §"Per-mode echo schema" table above, including `min_awake_s`) and the rule: emitted only on cold boot + on-change; `max_offline` never on the wire.
- **Acceptance:** PROTOCOL.md lists `set-mode`/`set-name`, omits the two retired verbs, and documents the echo block byte-for-byte matching `src/node_config.toit`'s `build-node-config` output.

## Task P2: Ingest + persist the `node_config` echo to sqlite

- Parse the optional top-level `node_config` object from the report body (`report?id=`).
- Persist it as the node's cached effective config (mode, min_awake_s, max_awake_s, max_asleep_s | poll_interval_s, name). Absent block → leave the cache unchanged (steady-state report).
- **Acceptance:** a report carrying `node_config` updates the stored row; a subsequent report without it does not clobber the cache; a deep-sleep echo and an always-on echo each round-trip their native fields.

## Task P3: Expose persisted config via `GET /api/nodes/{sel}` + apiclient

- Add `node_config` (the persisted map) to the node-detail JSON response.
- Add `NodeConfig map[string]any \`json:"node_config"\`` to `apiclient.NodeDetailResp` (`devsdk/apiclient/client.go:377`).
- **Acceptance:** `NodeDetail(sel).NodeConfig` returns the last echoed block. **This unblocks nodus-cli Task B1's convergence poll** — `tool/go.mod` already depends on this module, so bumping the porta dep after this lands makes `go test ./cli/` green.

## Task P4: Derive liveness; retire `max_offline`

- Compute `offline = 3 × cadence`, `cadence = (mode=="deep-sleep") ? max_asleep_s : poll_interval_s`, from the persisted echo.
- Remove the stored/settable `max_offline`: drop `max_offline_s` from `PATCH /api/nodes/{sel}` and from `apiclient.PatchNode` (`devsdk/apiclient/client.go:181`); stop reading `health.report_interval` (nodus no longer sends it — read cadence from the echo).
- **Acceptance:** an always-on node (60 s) flips offline after ~180 s of silence; a deep-sleep node (`max_asleep_s=900`) after ~45 min; no UI/API path can set `max_offline`.

## Task P5: Remove config origination from porta UI/CLI

- Remove porta's own UI/CLI entry points for `set-power-mode`, `set-poll-interval`, `max-offline`, and `rename`. porta still **transports** these via the queue (commands enqueued by nodus-cli) and **displays** node config read-only — it just no longer **originates** any of it.
- **Acceptance:** porta exposes no command/flag/form that *creates* a config change; the node-detail view shows mode/cadence/name read-only.

---

## Cross-repo sequencing & integration test

1. **Part A** (nodus firmware) — fully self-contained; land first. Host suites green.
2. **Part C / P1–P4** (porta) — land the ingest + `NodeConfig` exposure. **P3 must land before Part B's `go test` can pass** (the convergence poll reads `NodeDetailResp.NodeConfig`).
3. **Part B** (nodus CLI) — bump the `github.com/davidg238/porta` dep in `tool/go.mod` to the commit carrying P3, then land. `go test ./...` green.
4. **Part C / P5** (porta UI removal) — land last, once nodus-cli owns origination.

- [ ] **Integration test (hardware, after all parts land):**
  1. Flash a node over USB (wifi + gateway). Confirm its first report carries a `node_config` block (cold boot) and porta persists it.
  2. `nodus mode deep-sleep -d <node> --min-awake 5 --max-awake 20 --max-asleep 300` → CLI prints `enqueued` then `converged ✓` once the node applies + re-echoes.
  3. `nodus rename --device <node> --name lab-door` → `converged ✓`; porta detail shows the new name.
  4. Power-cycle (reflash) → boot echo re-appears, porta cache heals.
  5. Verify porta flips the node offline at ~3× its cadence after it's powered down.

---

## Self-review

**Spec coverage** (against `docs/specs/2026-06-08-node-config-ownership-design.md`):
- §3.1 atomic `set-mode` → A1 (validate/apply), A2 (decode), B2 (CLI). ✅
- §3.2 `set-name` → A1, A2, B3. ✅
- §3.3 telemetry stays separate → untouched (`set-forward` not modified). ✅
- §4 boot+on-change echo, per-mode schema → A1 (builder), A3 (report), A4 (emit gate). ✅ (schema extended with `min_awake_s` per locked decision.)
- §5 convergence-by-default → B1, wired in B2/B3. ✅
- §6 `offline = 3 × cadence`, `max_offline` retired → P4. ✅
- §7 supervisor: de-hard-code awake, store name, canonical `poll_interval_s`, atomic apply, echo, runtime mode → A4. ✅
- §8 porta coordination → P1–P5. ✅
- §9 scope (parked items untouched: telemetry cadence decoupling, always-on cadence settability, ETag) → not implemented, by design. ✅
- §10 testing → host tests A1/A2/A3, Go tests B1–B5, porta acceptance P1–P5, HW integration. ✅

**Type consistency:** NVS keys (`min_awake_s`/`max_awake_s`/`poll_interval_s`/`power_mode`/`name`) identical across `node_config.toit`, the echo block, the CLI args, and the porta contract. `node_config` is the report key everywhere; `NodeConfig` the Go field. `buildSetModeArgs` mirrors `validate-set-mode`'s rules (positive caps, `min ≤ max`).

**Placeholder scan:** every code step carries complete code; commands have expected output; no TBD/"handle errors"/"similar to". porta tasks are deliberately contract-level (acceptance criteria, not code) per the locked decision — flagged, not silent.
