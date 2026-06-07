# Northbound channels (c) — door example Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship nodus's first deep-sleep duty-cycle example — a battery reed-switch door sensor that wakes on a door edge, reports the transition as porta telemetry, pays the radio spike only on OPENs, and batches a standalone CLOSE to RAM for free.

**Architecture:** A run-once `examples/door/` payload drives a power state machine built from pure, host-tested logic (debounce, reed level→state mapping, the wake push-decision, the deferred-close queue codec). Two library-side enablers: a generic supervisor "arm the opposite edge of the pin's current level" wake change (pure decision in `src/wake_arm.toit`), and an additive `report … --timestamp` on the telemetry service so a deferred close carries its true earlier event time. "No radio on a standalone close" falls out of (a)+(b) with no new supervisor mechanism: a close wake pushes nothing → the metric ring stays empty → `flush-telemetry_` early-returns before Wi-Fi.

**Tech Stack:** Toit (SDK `v2.0.0-alpha.192`), nodus package, classic ESP32 (Xtensa), porta gateway wire (JSONL `data?id=`). Host suites via `toit <path>_test.toit`. Pure-vs-device split per spec §8 (no `gpio`/`esp32`/ADC/`Bucket` in tested logic).

**Source spec:** `docs/specs/2026-06-06-northbound-channels-c-door-example-design.md`

**Cross-repo dependency:** Task 1 emits an additive `"ts"` on the metric wire entry. porta must ingest it as the metric's event time (else it ingest-stamps at receipt). A coordination doc (`docs/specs/porta-coordination-door-timestamp.md`) is a deliverable of Task 1; the porta side is built in parallel by claudePorta. The change is additive and lossless: an un-updated porta ignores the extra key.

---

## File structure

**Library (`src/`) — generic enablers, host-tested in `tests/`:**
- `src/wake_arm.toit` *(new)* — pure `resolve-wake-arm` + `WakeArm`; decides the single ext1 mode/mask from declared pins + current levels.
- `src/telemetry_service.toit` *(modify)* — additive `report … --timestamp`.
- `src/telemetry_codec.toit` *(modify)* — metric wire entries carry `"ts"`.
- `src/supervisor.toit` *(modify)* — `arm-wakeups` uses `resolve-wake-arm` + reads pin levels; implement `gpio-low` arming + arm-opposite for both-edge pins; reorder arming to after the observe/flush so it reads the settled level.

**Example (`examples/door/`) — door-specific, tested in-place (vindriktning precedent):**
- `examples/door/package.yaml` + `package.lock` *(new)* — sub-package, `path: ../..` dep.
- `examples/door/debounce.toit` + `debounce_test.toit` *(new)* — pure switch debounce.
- `examples/door/door_logic.toit` + `door_logic_test.toit` *(new)* — reed level→state mapping + the wake push-decision state machine + `PushDecision`.
- `examples/door/queue.toit` + `queue_test.toit` *(new)* — deferred-close queue codec (depth-1, versioned).
- `examples/door/door.toit` *(new)* — run-once deep-sleep entrypoint wiring it all to hardware.
- `examples/door/door.pod.yaml` *(new)* — `run-once`, triggers `boot, gpio-high=0, gpio-low=0, interval=3600`.
- `examples/door/README.md` *(new)* — power story, forwarding policy, fwkb GPIO0 HW test.

**Coordination (`docs/`):**
- `docs/specs/porta-coordination-door-timestamp.md` *(new)* — the metric-`ts` wire proposal.

---

## Task 1: Telemetry `report --timestamp` + metric wire `ts`

**Files:**
- Modify: `src/telemetry_service.toit`
- Modify: `src/telemetry_codec.toit`
- Test: `tests/telemetry_service_test.toit`
- Test: `tests/telemetry_codec_test.toit`
- Create: `docs/specs/porta-coordination-door-timestamp.md`

- [ ] **Step 1: Write the failing test (service: explicit timestamp reaches the wire; default stamps now)**

Append to `tests/telemetry_service_test.toit` `main` (before the final `print`):

```toit
  // --- (c) report --timestamp carries the caller's event time onto the wire (additive). ---
  m2 := TelemetryBuffer --cap=8
  p2 := TelemetryServiceProvider --metric=m2 --prints=(PrintRing --cap=4) --logs=(LogRing --cap=4)
  p2.report "door" 0 --timestamp=12345
  w := p2.drain
  expect-equals 1 w.size
  expect-equals "metric" w[0]["kind"]
  expect-equals 12345 w[0]["ts"]
  // Default timestamp stamps now (present + positive).
  p2.report "door" 1
  w2 := p2.drain
  expect (w2[0].contains "ts")
  expect (w2[0]["ts"] > 0)
```

- [ ] **Step 2: Write the failing test (codec: metric wire entry carries `ts`)**

In `tests/telemetry_codec_test.toit`, after the existing `expect-equals 13.0 w[5]["value"]` line (the `pm25` metric assertions, ~line 71), add:

```toit
  expect-equals 8 w[5]["ts"]                            // metric carries its event ts (additive)
```

- [ ] **Step 3: Run tests to verify they fail**

Run: `toit tests/telemetry_service_test.toit && toit tests/telemetry_codec_test.toit`
Expected: FAIL — `report` has no `--timestamp` named arg / `w[0]` has no `"ts"` key / `w[5]["ts"]` is null.

- [ ] **Step 4: Add `--timestamp` to the telemetry service**

In `src/telemetry_service.toit`, change the interface method (the `report` line under `interface TelemetryService`):

```toit
  /** Reports a scalar metric $value under $name at optional event $timestamp (ns since epoch; default now). $value must be an int, float, bool, or string. */
  report name/string value --timestamp/int?=null -> none
```

Change the client method:

```toit
  report name/string value --timestamp/int?=null -> none: invoke_ TelemetryService.REPORT-INDEX [name, value, timestamp]
```

Change the provider `handle` REPORT-INDEX branch:

```toit
    if index == TelemetryService.REPORT-INDEX:
      return report arguments[0] arguments[1] --timestamp=arguments[2]
```

Change the provider `report` method:

```toit
  report name/string value --timestamp/int?=null -> none:
    ts := timestamp or Time.now.ns-since-epoch
    metric_.add {"ts": ts, "name": name, "value": value}
```

- [ ] **Step 5: Emit `ts` on the metric wire entry**

In `src/telemetry_codec.toit`, replace the `metric.do:` block's non-dropped branch so the metric entry carries its `ts`:

```toit
  metric.do: | e/Map |
    if e.get "dropped": out.add {"kind": "log", "level": "warn", "text": "telemetry: dropped $e["dropped"]"}
    else: out.add {"kind": "metric", "name": e["name"], "value": e["value"], "ts": e["ts"]}
```

- [ ] **Step 6: Run tests to verify they pass**

Run: `toit tests/telemetry_service_test.toit && toit tests/telemetry_codec_test.toit`
Expected: PASS (both print their `OK` line).

- [ ] **Step 7: Write the porta coordination doc**

Create `docs/specs/porta-coordination-door-timestamp.md`:

```markdown
# porta coordination — metric `ts` on `data?id=` entries (northbound-channels c)

**From:** nodus (node side) — *proposes*
**To:** porta (gateway side) — *owns `PROTOCOL.md`, ratifies the wire*
**Date:** 2026-06-06
**Status:** proposed — porta side built in parallel by claudePorta
**nodus source spec:** `nodus/docs/specs/2026-06-06-northbound-channels-c-door-example-design.md` §7

## Why

The (c) door example defers a standalone CLOSE to RAM and replays it on the next OPEN /
keep-alive wake. A deferred close must report its **true earlier event time**, not the
replay time. Today every `data?id=` entry is ingest-stamped by porta; per-entry `ts` from
the ring is dropped at `wire-entries`. (c) needs the metric's event `ts` to survive to porta.

## The wire delta (additive)

`nodus/src/telemetry_codec.toit:wire-entries` now emits `ts` (int, ns since epoch) on every
metric entry:

```json
{"kind": "metric", "name": "door", "value": 0, "ts": 1717689600000000000}
```

- `ts` is the event time captured at `TelemetryServiceClient.report … --timestamp`. For
  live (non-deferred) metrics it is the report instant; for a replayed deferred close it is
  the **original close instant**.
- Fully additive: `print` / `log` / `panic` / `reset` entries are unchanged. An un-updated
  porta ignores the extra key and ingest-stamps as before (lossless degradation).

## porta-side work (separate, on the porta repo)

- `internal/telemetry/parse.go` — read `raw["ts"]` (int, ns) on metric entries when present;
  fall back to ingest time when absent.
- Persist/render the metric event time from `ts` so the deferred close shows its real time.
- PROTOCOL.md §6 — note metric entries may carry an optional `ts` (ns since epoch, event time).
```

- [ ] **Step 8: Commit**

```bash
git add src/telemetry_service.toit src/telemetry_codec.toit tests/telemetry_service_test.toit tests/telemetry_codec_test.toit docs/specs/porta-coordination-door-timestamp.md
git commit -m "feat(nodus): additive report --timestamp + metric ts on the data wire (c)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 2: `wake_arm` pure decision (arm the opposite edge)

**Files:**
- Create: `src/wake_arm.toit`
- Test: `tests/wake_arm_test.toit`

- [ ] **Step 1: Write the failing test**

Create `tests/wake_arm_test.toit`:

```toit
// device/wake_arm_test.toit
import expect show *
import nodus.wake_arm show WakeArm resolve-wake-arm

main:
  // High-only pin: always wake-on-high (legacy behavior), level irrelevant.
  a := resolve-wake-arm --high-pins=[33] --low-pins=[] --levels={:}
  expect-equals (WakeArm --mask=(1 << 33) --on-any-high=true) a

  // Low-only pin: wake-on-low.
  b := resolve-wake-arm --high-pins=[] --low-pins=[5] --levels={:}
  expect-equals (WakeArm --mask=(1 << 5) --on-any-high=false) b

  // Both-edge pin currently LOW -> arm the opposite (rising / ANY_HIGH).
  c := resolve-wake-arm --high-pins=[0] --low-pins=[0] --levels={0: 0}
  expect-equals (WakeArm --mask=1 --on-any-high=true) c

  // Both-edge pin currently HIGH -> arm the opposite (falling / ALL_LOW).
  d := resolve-wake-arm --high-pins=[0] --low-pins=[0] --levels={0: 1}
  expect-equals (WakeArm --mask=1 --on-any-high=false) d

  // Nothing declared -> nothing to arm.
  expect-null (resolve-wake-arm --high-pins=[] --low-pins=[] --levels={:})

  // A both-edge pin with no recorded level defaults to low -> wake-on-high.
  e := resolve-wake-arm --high-pins=[0] --low-pins=[0] --levels={:}
  expect-equals (WakeArm --mask=1 --on-any-high=true) e

  // Conflicting directions in one sleep are unsupported (ext1 is single-mode).
  expect-throw "ext1 cannot arm both edges in one sleep":
    resolve-wake-arm --high-pins=[33] --low-pins=[5] --levels={:}

  print "wake_arm OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/wake_arm_test.toit`
Expected: FAIL — cannot find `nodus.wake_arm`.

- [ ] **Step 3: Write the implementation**

Create `src/wake_arm.toit`:

```toit
// device/wake_arm.toit — pure decision for the single ext1 deep-sleep wake arming. The
// supervisor reads each declared wake pin's current level on device and calls this to
// decide the one ext1 mode + mask; esp32.enable-external-wakeup stays on-device.

/**
The resolved ext1 wake arming for one sleep: a $mask of RTC GPIOs and the $on-any-high
  flag passed to esp32.enable-external-wakeup (true => ANY_HIGH / wake when any masked pin
  goes high; false => ALL_LOW / wake when all masked pins are low).
*/
class WakeArm:
  mask/int
  on-any-high/bool
  constructor --.mask --.on-any-high:

  operator == other -> bool:
    if other is not WakeArm: return false
    o := other as WakeArm
    return mask == o.mask and on-any-high == o.on-any-high

  hash-code -> int: return mask * 2 + (on-any-high ? 1 : 0)
  stringify -> string: return "WakeArm(mask=0x$(%x mask) on-any-high=$on-any-high)"

/**
Resolves the single ext1 wake to arm for this sleep from the declared trigger pins and
  their current levels. Returns null when nothing is armable.

A pin declared with BOTH gpio-high and gpio-low is a "wake on change" pin: arm the OPPOSITE
  of its current level ($levels[pin], default 0) so the next edge (either direction) wakes
  the node. A high-only pin always arms wake-on-high; a low-only pin arms wake-on-low. ext1
  is single-mode per sleep (one global ANY_HIGH or ALL_LOW), so this throws if the resolved
  set needs both directions at once — unreachable with a single both-edge pin (the door's
  case), where exactly one edge is armed per sleep.

$high-pins / $low-pins are the gpio-high / gpio-low pin lists (as parsed by Triggers).
*/
resolve-wake-arm --high-pins/List --low-pins/List --levels/Map -> WakeArm?:
  high-set := {}
  high-pins.do: high-set.add it
  low-set := {}
  low-pins.do: low-set.add it
  all := {}
  high-pins.do: all.add it
  low-pins.do: all.add it

  wake-high := {}    // pins to arm wake-on-high
  wake-low := {}     // pins to arm wake-on-low
  all.do: | pin/int |
    both := (high-set.contains pin) and (low-set.contains pin)
    if both:
      level := levels.get pin --if-absent=: 0
      if level == 0: wake-high.add pin     // currently low -> wake on the rising edge
      else: wake-low.add pin               // currently high -> wake on the falling edge
    else if high-set.contains pin:
      wake-high.add pin
    else:
      wake-low.add pin

  if wake-high.is-empty and wake-low.is-empty: return null
  if not wake-high.is-empty and not wake-low.is-empty:
    throw "ext1 cannot arm both edges in one sleep"
  on-any-high := not wake-high.is-empty
  mask := 0
  (on-any-high ? wake-high : wake-low).do: mask |= 1 << it
  return WakeArm --mask=mask --on-any-high=on-any-high
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/wake_arm_test.toit`
Expected: PASS — prints `wake_arm OK`.

- [ ] **Step 5: Commit**

```bash
git add src/wake_arm.toit tests/wake_arm_test.toit
git commit -m "feat(nodus): pure ext1 arm-opposite-of-current-level decision (c)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 3: Supervisor — `gpio-low` arming + arm-opposite, read levels, reorder

**Files:**
- Modify: `src/supervisor.toit` (imports; `arm-wakeups`; new `read-pin-levels`; move the arm call in deep-sleep `main`)

This is a device-side wiring change with no new host test (the decision logic is covered by `tests/wake_arm_test.toit`). Verify via `toit analyze` (no host harness exercises `gpio`/`esp32`); HW-verified in Task 11.

- [ ] **Step 1: Add imports**

In `src/supervisor.toit`, add to the import block (after `import esp32`):

```toit
import gpio
```

And after the existing `import .gateway_config show GatewayConfig resolve-gateway-config KEY-GROUP` line:

```toit
import .wake_arm show WakeArm resolve-wake-arm
```

- [ ] **Step 2: Replace `arm-wakeups` and add `read-pin-levels`**

Replace the whole `arm-wakeups` function (currently lines ~460-466) with:

```toit
/**
Re-arms the GPIO (ext1) wake for the next deep-sleep from installed apps' triggers. Reads
  each declared pin's current level on device and asks $resolve-wake-arm for the single ext1
  mode/mask: a pin declared with both gpio-high and gpio-low arms the OPPOSITE of its current
  level ("wake on change"); high-only arms wake-on-high (legacy); low-only arms wake-on-low.
  Call this just before deep-sleep so the level read reflects the settled post-observe state.
*/
arm-wakeups inventory/Inventory -> none:
  high-pins := []
  low-pins := []
  inventory.apps.do: | _ a/InstalledApp |
    a.triggers.gpio-high.do: high-pins.add it
    a.triggers.gpio-low.do: low-pins.add it
  if high-pins.is-empty and low-pins.is-empty: return
  levels := read-pin-levels (high-pins + low-pins)
  arm/WakeArm? := resolve-wake-arm --high-pins=high-pins --low-pins=low-pins --levels=levels
  if arm == null: return
  esp32.enable-external-wakeup arm.mask arm.on-any-high
  print "supervisor: armed ext1 wake mask=0x$(%x arm.mask) on-any-high=$arm.on-any-high"

/**
Reads each pin's current input level (0/1) into a pin->level map. Active-low sensors
  (reed-to-GND, the GPIO0 BOOT button) use a pull-up, so a resting pin reads high. On-device
  only — the gpio read throws on host; arm-wakeups is exercised only on hardware.
*/
read-pin-levels pins/List -> Map:
  levels := {:}
  pins.do: | pin/int |
    if not (levels.contains pin):
      p := gpio.Pin pin --input --pull-up
      try: levels[pin] = p.get
      finally: p.close
  return levels
```

- [ ] **Step 3: Reorder the arm call in deep-sleep `main`**

In `main`, the deep-sleep branch currently calls `arm-wakeups inventory` right after `start-installed` (~line 134-136). Remove that call from there so the block reads:

```toit
  // --- deep-sleep mode (default, unchanged below) ---
  run-once-handles := start-installed inventory

  if run-once-handles.is-empty:
```

Then add the arm call **after** `flush-telemetry_` and **before** the final deep-sleep, so it reads the settled pin level (after the run-once observe window). The end of `main` becomes:

```toit
  flush-telemetry_ bucket id gw

  // Arm the next wake from the settled post-observe pin levels (a door that closed during
  // the observe window must arm for OPEN, not the level read at wake).
  arm-wakeups inventory

  print "supervisor: deep-sleeping for $(poll-interval-s)s"
  esp32.deep-sleep (Duration --s=poll-interval-s)
```

(Leave the `arm-wakeups inventory` call in `run-always-on` as-is — always-on never deep-sleeps, so ext1 arming is a harmless no-op there.)

- [ ] **Step 4: Verify the supervisor still analyzes clean**

Run: `toit analyze src/supervisor.toit`
Expected: no new errors (a pre-existing `schedule_store` deprecation warning is acceptable; nothing referencing `wake_arm`, `gpio`, `arm-wakeups`, or `read-pin-levels`).

- [ ] **Step 5: Run the full host suite to confirm no regression**

Run: `for t in tests/*_test.toit; do echo "== $t"; toit "$t" || break; done`
Expected: every suite prints its `OK` line; none fail.

- [ ] **Step 6: Commit**

```bash
git add src/supervisor.toit
git commit -m "feat(nodus): supervisor gpio-low + arm-opposite wake, settled-level arming (c)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 4: `examples/door/` sub-package scaffold

**Files:**
- Create: `examples/door/package.yaml`
- Create: `examples/door/package.lock` (generated)

- [ ] **Step 1: Create the package manifest**

Create `examples/door/package.yaml`:

```yaml
name: door
dependencies:
  nodus:
    path: ../..
```

- [ ] **Step 2: Generate the lockfile**

Run: `cd examples/door && toit pkg install`
Expected: creates `examples/door/package.lock` resolving the `nodus` path dep (no network needed for a path dependency).

- [ ] **Step 3: Commit**

```bash
git add examples/door/package.yaml examples/door/package.lock
git commit -m "chore(nodus): scaffold examples/door sub-package (c)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 5: Debounce (pure)

**Files:**
- Create: `examples/door/debounce.toit`
- Test: `examples/door/debounce_test.toit`

- [ ] **Step 1: Write the failing test**

Create `examples/door/debounce_test.toit`:

```toit
// examples/door/debounce_test.toit
import expect show *
import .debounce show debounced-level

main:
  // Clean steady reading settles immediately.
  expect-equals 1 (debounced-level [1, 1, 1])
  expect-equals 0 (debounced-level [0, 0, 0])
  // Bounce then settle high.
  expect-equals 1 (debounced-level [0, 1, 0, 1, 1, 1])
  // Bounce then settle low.
  expect-equals 0 (debounced-level [1, 0, 1, 0, 0, 0])
  // Never stabilizes within the sequence -> null.
  expect-null (debounced-level [1, 0, 1, 0])
  // Tunable stability window.
  expect-equals 1 (debounced-level [0, 1, 1] --required-stable=2)
  expect-null (debounced-level [0, 1, 0] --required-stable=2)
  expect-throw "INVALID_ARGUMENT": debounced-level [1] --required-stable=0
  print "debounce OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit examples/door/debounce_test.toit`
Expected: FAIL — cannot find `.debounce`.

- [ ] **Step 3: Write the implementation**

Create `examples/door/debounce.toit`:

```toit
// examples/door/debounce.toit — pure switch debounce. Mechanical/reed contacts bounce; after
// an edge we resample until the level holds steady (DigiKey debounce note + tsk_pwr_sw). The
// Pin.get / sleep are injected by door.toit on device, so the logic is hardware-free + tested.

/**
Returns the debounced settled level from a sequence of raw $samples (each 0/1), accepting the
  first level that repeats $required-stable times in a row, or null if the sequence never
  settles. Models "wait the bounce window, then resample until the reading holds steady".
*/
debounced-level samples/List --required-stable/int=3 -> int?:
  if required-stable < 1: throw "INVALID_ARGUMENT"
  run := 0
  last/int? := null
  samples.do: | s/int |
    if s == last: run++
    else: run = 1
    last = s
    if run >= required-stable: return s
  return null
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit examples/door/debounce_test.toit`
Expected: PASS — prints `debounce OK`.

- [ ] **Step 5: Commit**

```bash
git add examples/door/debounce.toit examples/door/debounce_test.toit
git commit -m "feat(door): pure switch debounce (c)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 6: Door logic — reed level→state mapping (pure)

**Files:**
- Create: `examples/door/door_logic.toit`
- Test: `examples/door/door_logic_test.toit`

- [ ] **Step 1: Write the failing test**

Create `examples/door/door_logic_test.toit`:

```toit
// examples/door/door_logic_test.toit
import expect show *
import .door_logic show STATE-OPEN STATE-CLOSED level-to-state

main:
  // Normally-open reed (and the active-low GPIO0 button): level 0 = closed, 1 = open.
  expect-equals STATE-CLOSED (level-to-state 0 --reed-no=true)
  expect-equals STATE-OPEN   (level-to-state 1 --reed-no=true)
  // Normally-closed reed inverts.
  expect-equals STATE-OPEN   (level-to-state 0 --reed-no=false)
  expect-equals STATE-CLOSED (level-to-state 1 --reed-no=false)
  print "door_logic level-map OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit examples/door/door_logic_test.toit`
Expected: FAIL — cannot find `.door_logic`.

- [ ] **Step 3: Write the implementation**

Create `examples/door/door_logic.toit`:

```toit
// examples/door/door_logic.toit — pure door logic: reed level->state mapping and the wake
// push-decision state machine (Task 7). No hardware here; door.toit injects the readings.

STATE-OPEN ::= "open"
STATE-CLOSED ::= "closed"

/**
Maps a debounced pin $level (0/1) to the logical door state, honoring the reed wiring. A
  normally-open (NO) reed closes its contact when the magnet is near (door CLOSED), pulling
  an active-low input low; so for $reed-no, level 0 => closed and level 1 => open. A
  normally-closed (NC) reed inverts that.
*/
level-to-state level/int --reed-no/bool -> string:
  closed-level := reed-no ? 0 : 1
  return level == closed-level ? STATE-CLOSED : STATE-OPEN
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit examples/door/door_logic_test.toit`
Expected: PASS — prints `door_logic level-map OK`.

- [ ] **Step 5: Commit**

```bash
git add examples/door/door_logic.toit examples/door/door_logic_test.toit
git commit -m "feat(door): pure reed level->state mapping (c)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 7: Door logic — wake push-decision state machine (pure)

**Files:**
- Modify: `examples/door/door_logic.toit` (add `PushDecision`, `decide-push`, helpers)
- Test: `examples/door/door_logic_test.toit` (extend)

- [ ] **Step 1: Write the failing test**

Append to `examples/door/door_logic_test.toit` `main` (before the final `print`), then update the final `print` text to `"door_logic OK"`:

```toit
  // --- decide-push: the wake push-decision state machine (spec §3). ---

  // OPEN edge wake, no pending close -> push open now, no queue.
  o := decide-push --state=STATE-OPEN --pending=null --keep-alive=false --now=100
  expect-equals 1 o.rows.size
  expect-equals "door" o.rows[0]["name"]
  expect-equals 1 o.rows[0]["value"]
  expect-equals 100 o.rows[0]["ts"]
  expect-null o.queue

  // OPEN edge wake WITH a pending close -> deferred close first (its ts), then open; queue cleared.
  pend := {"state": STATE-CLOSED, "event_ts": 50}
  o2 := decide-push --state=STATE-OPEN --pending=pend --keep-alive=false --now=100
  expect-equals 2 o2.rows.size
  expect-equals 0 o2.rows[0]["value"]
  expect-equals 50 o2.rows[0]["ts"]            // deferred close keeps its true earlier time
  expect-equals 1 o2.rows[1]["value"]
  expect-equals 100 o2.rows[1]["ts"]
  expect-null o2.queue

  // Standalone CLOSE edge wake -> push NOTHING, queue the close (no radio falls out of this).
  c := decide-push --state=STATE-CLOSED --pending=null --keep-alive=false --now=200
  expect o.rows is List
  expect-equals 0 c.rows.size
  expect-equals STATE-CLOSED c.queue["state"]
  expect-equals 200 c.queue["event_ts"]

  // Keep-alive (timer/cold) wake while CLOSED, with a pending close -> flush both, clear queue.
  ka := decide-push --state=STATE-CLOSED --pending=pend --keep-alive=true --now=300
  expect-equals 2 ka.rows.size
  expect-equals 0 ka.rows[0]["value"]
  expect-equals 50 ka.rows[0]["ts"]
  expect-equals 0 ka.rows[1]["value"]
  expect-equals 300 ka.rows[1]["ts"]
  expect-null ka.queue

  // Battery threads onto the live row and into the queued record.
  b := decide-push --state=STATE-OPEN --pending=null --keep-alive=false --now=400 --battery=3.7
  expect-equals 2 b.rows.size
  expect-equals "door" b.rows[0]["name"]
  expect-equals "battery" b.rows[1]["name"]
  expect-equals 3.7 b.rows[1]["value"]
  bc := decide-push --state=STATE-CLOSED --pending=null --keep-alive=false --now=500 --battery=3.6
  expect-equals 3.6 bc.queue["battery"]
```

(Change the final line from `print "door_logic level-map OK"` to `print "door_logic OK"`.)

- [ ] **Step 2: Run test to verify it fails**

Run: `toit examples/door/door_logic_test.toit`
Expected: FAIL — `decide-push` / `PushDecision` undefined.

- [ ] **Step 3: Write the implementation**

Append to `examples/door/door_logic.toit`:

```toit
/**
The outcome of one wake's push-decision: the metric $rows to push now (each a Map with
  "name", "value", "ts"; battery is its own row), and the new pending-close $queue record
  (null clears it). Radio bring-up is NOT decided here — pushing rows fills the metric ring,
  which the supervisor's flush turns into a single radio session; pushing nothing leaves the
  ring empty so the flush never opens Wi-Fi (the "no radio on a standalone close" power story).
*/
class PushDecision:
  rows/List
  queue/Map?
  constructor --.rows --.queue:

/**
Decides what to push and the new queue for one wake (spec §3), given the debounced $state,
  the $pending close record (or null), whether the radio is up anyway this wake ($keep-alive
  — true for a timer/keep-alive/cold wake, false for a door-edge-only wake), the event
  timestamp $now (ns since epoch), and the optional $battery reading.

- OPEN: report any pending close first (with its true earlier ts), then the open; clear queue.
- CLOSED + keep-alive: radio is up, so flush any pending close + report the current closed; clear.
- CLOSED + not keep-alive (standalone close edge): push nothing, queue the close + its ts.
*/
decide-push --state/string --pending/Map? --keep-alive/bool --now/int --battery/float?=null -> PushDecision:
  if state == STATE-OPEN:
    rows := []
    if pending: rows.add-all (deferred-rows_ pending)
    rows.add-all (live-rows_ 1 now battery)
    return PushDecision --rows=rows --queue=null
  // CLOSED:
  if keep-alive:
    rows := []
    if pending: rows.add-all (deferred-rows_ pending)
    rows.add-all (live-rows_ 0 now battery)
    return PushDecision --rows=rows --queue=null
  // Standalone close edge: queue it, push nothing (the empty ring keeps the radio dark).
  rec := {"state": STATE-CLOSED, "event_ts": now}
  if battery != null: rec["battery"] = battery
  return PushDecision --rows=[] --queue=rec

/** Metric rows for a live (current-wake) transition: door=$value, plus battery when present. */
live-rows_ value/int now/int battery/float? -> List:
  rows := [{"name": "door", "value": value, "ts": now}]
  if battery != null: rows.add {"name": "battery", "value": battery, "ts": now}
  return rows

/** Metric rows replaying a queued close $rec at its true earlier event_ts. */
deferred-rows_ rec/Map -> List:
  rows := [{"name": "door", "value": 0, "ts": rec["event_ts"]}]
  if rec.contains "battery": rows.add {"name": "battery", "value": rec["battery"], "ts": rec["event_ts"]}
  return rows
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit examples/door/door_logic_test.toit`
Expected: PASS — prints `door_logic OK`.

- [ ] **Step 5: Commit**

```bash
git add examples/door/door_logic.toit examples/door/door_logic_test.toit
git commit -m "feat(door): pure wake push-decision state machine (c)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 8: Deferred-close queue codec (pure)

**Files:**
- Create: `examples/door/queue.toit`
- Test: `examples/door/queue_test.toit`

- [ ] **Step 1: Write the failing test**

Create `examples/door/queue_test.toit`:

```toit
// examples/door/queue_test.toit
import expect show *
import .queue show encode-queue decode-queue QUEUE-VERSION

main:
  // Round-trip a close record.
  rec := {"state": "closed", "event_ts": 12345}
  enc := encode-queue rec
  expect-equals QUEUE-VERSION enc["v"]
  dec := decode-queue enc
  expect-equals "closed" dec["state"]
  expect-equals 12345 dec["event_ts"]

  // Optional battery survives the round-trip.
  encb := encode-queue {"state": "closed", "event_ts": 1, "battery": 3.7}
  expect-equals 3.7 (decode-queue encb)["battery"]

  // Absent / garbage / wrong-version RAM decodes to null (validity discipline).
  expect-null (decode-queue null)
  expect-null (decode-queue 42)
  expect-null (decode-queue "garbage")
  expect-null (decode-queue {"event_ts": 1})                 // no version marker
  expect-null (decode-queue {"v": 999, "event_ts": 1})       // wrong version
  expect-null (decode-queue {"v": QUEUE-VERSION})            // version but no event_ts
  print "queue OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit examples/door/queue_test.toit`
Expected: FAIL — cannot find `.queue`.

- [ ] **Step 3: Write the implementation**

Create `examples/door/queue.toit`:

```toit
// examples/door/queue.toit — the deferred-close queue codec. Depth-1: at most one pending
// close survives between wakes. Stored in a RAM Bucket (survives deep-sleep, not power loss —
// acceptable for a door event). A version marker distinguishes a real entry from
// uninitialised/garbage RAM (same discipline as schedule_store).

QUEUE-VERSION ::= 1

/** Encodes a pending-close $record ({state, event_ts, battery?}) to a versioned map for RAM storage. */
encode-queue record/Map -> Map:
  out := {"v": QUEUE-VERSION, "state": record["state"], "event_ts": record["event_ts"]}
  if record.contains "battery": out["battery"] = record["battery"]
  return out

/** Decodes a stored RAM value back to a pending-close record, or null if absent/garbage/wrong version. */
decode-queue stored/any -> Map?:
  if stored is not Map: return null
  m := stored as Map
  if (m.get "v") != QUEUE-VERSION: return null
  if not (m.contains "event_ts"): return null
  rec := {"state": m.get "state", "event_ts": m["event_ts"]}
  if m.contains "battery": rec["battery"] = m["battery"]
  return rec
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit examples/door/queue_test.toit`
Expected: PASS — prints `queue OK`.

- [ ] **Step 5: Commit**

```bash
git add examples/door/queue.toit examples/door/queue_test.toit
git commit -m "feat(door): pure deferred-close queue codec (c)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 9: `door.toit` entrypoint (device)

**Files:**
- Create: `examples/door/door.toit`

Device wiring — no host test (it touches `gpio`/`esp32`/`Bucket`/the telemetry RPC). Verify by compiling to a snapshot; HW-verified in Task 11.

- [ ] **Step 1: Write the entrypoint**

Create `examples/door/door.toit`:

```toit
// examples/door/door.toit — battery reed door sensor, deep-sleep run-once. Wakes on a door
// edge (ext1, armed opposite by the supervisor) or the keep-alive timer, reports the
// transition as porta telemetry (door=1 open / 0 closed), and on a standalone CLOSE queues it
// to RAM WITHOUT bringing the radio up: it pushes nothing -> the metric ring stays empty ->
// the supervisor's flush never opens Wi-Fi. The next OPEN / keep-alive replays the deferred
// close with its true earlier timestamp. Diagnostics go through `log`; for the power story the
// node's forwarding policy must be `--print off --log off --telemetry on` (FATAL/panic still
// always ship). Install with --lifecycle=run-once on a deep-sleep node.
import esp32
import gpio
import log
import system.storage
import nodus.telemetry_service show TelemetryServiceClient
import .debounce show debounced-level
import .door_logic show STATE-OPEN STATE-CLOSED level-to-state decide-push PushDecision
import .queue show encode-queue decode-queue

REED-PIN ::= 0             // GPIO0 = onboard SELECT/BOOT button on fwkb (RTC-capable, active-low).
REED-NO ::= true           // normally-open reed (and the active-low button): level 0 = closed.
BOUNCE-MS ::= 50           // resample window per the prior art.
SAMPLES ::= 5              // reads taken across the bounce window.
OBSERVE-CLOSE-MS ::= 5000  // after an OPEN, stay awake this long watching for a quick close.
QUEUE-KEY ::= "pending-close"

main:
  ram := storage.Bucket.open --ram "door"
  pin := gpio.Pin REED-PIN --input --pull-up
  state := read-state pin
  pending := decode-queue (ram.get QUEUE-KEY --if-absent=: null)
  // A door-edge-only wake (ext1) is the only case where the radio is NOT already coming up.
  edge-wake := esp32.wakeup-cause == esp32.WAKEUP-EXT1

  decision := decide-push --state=state --pending=pending --keep-alive=(not edge-wake)
      --now=Time.now.ns-since-epoch --battery=read-battery
  apply-decision decision ram

  // Spec §3 step 1: on an OPEN, stay awake briefly watching for a quick close (radio is/will
  // be up, so a close within the window is nearly free).
  if state == STATE-OPEN: watch-for-close pin ram

  pin.close
  // The supervisor waits for this run-once payload, flushes the metric ring (radio up iff
  // non-empty), arms the next ext1 wake from the settled level, and deep-sleeps.

/** Reads the debounced logical door state: sample across the bounce window, settle, map. */
read-state pin/gpio.Pin -> string:
  samples := []
  SAMPLES.repeat:
    samples.add pin.get
    sleep --ms=(BOUNCE-MS / SAMPLES)
  level := debounced-level samples
  if level == null:
    log.warn "door: level never settled, using last sample"
    level = samples.last
  return level-to-state level --reed-no=REED-NO

/** Persists the queue, then pushes the decision's metric rows (radio bring-up is the supervisor's). */
apply-decision decision/PushDecision ram/storage.Bucket -> none:
  if decision.queue != null:
    ram[QUEUE-KEY] = encode-queue decision.queue
    log.info "door: queued close @ $(decision.queue["event_ts"]) (no radio)"
  else:
    ram.remove QUEUE-KEY
  if decision.rows.is-empty: return
  tel := TelemetryServiceClient
  tel.open
  try:
    decision.rows.do: | r/Map | tel.report r["name"] r["value"] --timestamp=r["ts"]
    log.info "door: reported $(decision.rows.size) row(s)"
  finally:
    tel.close

/** After an OPEN, watch up to OBSERVE-CLOSE-MS; report a debounced close if it happens, then return. */
watch-for-close pin/gpio.Pin ram/storage.Bucket -> none:
  deadline := Time.monotonic-us + OBSERVE-CLOSE-MS * 1000
  while Time.monotonic-us < deadline:
    sleep --ms=BOUNCE-MS
    if (read-state pin) == STATE-CLOSED:
      log.info "door: close within observe window"
      d := decide-push --state=STATE-CLOSED --pending=null --keep-alive=true
          --now=Time.now.ns-since-epoch --battery=read-battery
      apply-decision d ram
      return

/** Battery voltage via ADC, or null when the board carries no divider. Device-only stub for now. */
read-battery -> float?:
  return null   // Wire an adc.Adc read on the battery-divider pin when the HW has one (optional, spec §7).
```

- [ ] **Step 2: Compile to a snapshot to verify it builds**

Run: `toit compile -s -o /tmp/door.snapshot examples/door/door.toit`
Expected: compiles with no errors.

- [ ] **Step 3: Commit**

```bash
git add examples/door/door.toit
git commit -m "feat(door): deep-sleep run-once entrypoint wiring the power state machine (c)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 10: `door.pod.yaml` + README

**Files:**
- Create: `examples/door/door.pod.yaml`
- Create: `examples/door/README.md`

- [ ] **Step 1: Write the pod spec**

Create `examples/door/door.pod.yaml`:

```yaml
$schema: https://toit.io/schemas/artemis/pod-specification/v1.json
name: door
sdk-version: v2.0.0-alpha.192
containers:
  door:
    entrypoint: door.toit
    lifecycle: run-once
    triggers: [boot, gpio-high=0, gpio-low=0, interval=3600]
    runlevel: 3
```

- [ ] **Step 2: Verify the pod parses with the tooling**

Run: `cd tool && go test ./pod/...`
Expected: PASS (the existing `tool/pod` suite stays green; `gpio-high=0`/`gpio-low=0`/`interval=3600` are accepted by `validateTriggers`).

- [ ] **Step 3: Write the README**

Create `examples/door/README.md`:

```markdown
# door — deep-sleep battery reed door sensor (northbound-channels c)

nodus's first **deep-sleep duty-cycle** example. A battery reed-switch door sensor that
sleeps, wakes on a door edge (or the keep-alive timer), reports, and sleeps again. It is also
the first consumer to prove the clean northbound channels: pure-metric telemetry on the porta
sink (a), forwarded under the `telemetry` gate (b), with leveled `log` diagnostics.

## Power story

The Wi-Fi radio bring-up is a ~400 mA spike vs ~40 mA running, so the goal is to **pay the
radio spike only on door OPENs** (the actionable, often security-relevant event) and **batch
closes for free**:

1. **OPEN wake** → report the open, stay awake ≤5 s watching for a quick close (reported too,
   radio already up), then sleep armed for CLOSE.
2. **Standalone CLOSE wake** → **no radio**: queue the close (+ its true timestamp) to RAM,
   sleep armed for OPEN.
3. **Next OPEN wake** → report the queued close first (its real earlier time), then the open.
4. **Keep-alive timer wake** → the radio is up for the poll anyway, so it flushes any queued
   close — bounding how stale a buffered close can get.

"No radio on a standalone close" needs no new supervisor mechanism: the payload pushes
nothing on a close → the metric ring stays empty → `flush-telemetry_` early-returns before
Wi-Fi. The radio comes up only when there is something eligible to ship.

## Required forwarding policy

For the power story to hold, **print and log forwarding must be off** so the supervisor's
own serial chatter never brings the radio up on a close wake:

```
porta device set-forward -d <node> --print off --log off --telemetry on
```

FATAL-level logs and panics always ship regardless of the gates.

## fwkb HW test (no reed wiring)

The reed pin defaults to **GPIO0 — the onboard SELECT/BOOT button** (RTC-capable, active-low
via pull-up). Press = closed, release = open.

1. Flash a door node (`nodus flash …`), provision the gateway, set the forwarding policy above.
2. Deploy: `porta container install door <door.bin> -d <node> --lifecycle run-once` (or
   `nodus run examples/door/door.toit -d <node> --lifecycle run-once`).
3. Observe over serial / `nodus monitor`:
   - Release (open) then press (close) within 5 s → one radio session reporting both.
   - A standalone press (close) → no radio, a `queued close` log line.
   - Next release (open) → reports the deferred close (earlier ts) then the open.
   - Confirm the keep-alive flush and **zero radio bring-up on a standalone close**.

## Pure vs device

Host-tested pure logic carries the correctness: `debounce.toit`, `door_logic.toit` (reed
level→state + the wake push-decision), `queue.toit` (the deferred-close codec), and the
supervisor's `wake_arm.toit` (arm the opposite edge). `door.toit` is the thin device shell:
`gpio.Pin` reads, the RAM `Bucket`, the telemetry RPC, deep-sleep.
```

- [ ] **Step 4: Commit**

```bash
git add examples/door/door.pod.yaml examples/door/README.md
git commit -m "docs(door): pod spec + README (power story, forwarding, fwkb GPIO0 test) (c)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Task 11: Full-suite verification + image build

**Files:** none (verification only)

- [ ] **Step 1: Run every host suite (library + door example)**

Run:
```bash
for t in tests/*_test.toit examples/door/*_test.toit; do echo "== $t"; toit "$t" || { echo "FAILED: $t"; break; }; done
```
Expected: every suite prints its `OK` line; no `FAILED:` line. (Confirms the prior 23 library suites plus the 3 new door suites — debounce, door_logic, queue — are green.)

- [ ] **Step 2: Analyze the changed library sources**

Run: `toit analyze src/supervisor.toit src/wake_arm.toit src/telemetry_service.toit src/telemetry_codec.toit`
Expected: no new errors (a pre-existing `schedule_store` deprecation warning is acceptable).

- [ ] **Step 3: Build the door payload image (snapshot → relocated ESP32 image)**

Run:
```bash
toit compile -s -o /tmp/door.snapshot examples/door/door.toit && \
toit tool snapshot-to-image -m32 --format=binary -o /tmp/door.bin /tmp/door.snapshot
```
Expected: produces `/tmp/door.bin` with no errors.

- [ ] **Step 4: Final commit (if any verification fix was needed)**

If steps 1-3 surfaced a fix, commit it:
```bash
git add -A
git commit -m "test(door): green host suites + door image builds (c)

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```
Otherwise note that verification passed with no changes.

---

## Manual HW acceptance (after merge, on fwkb — not a code step)

Per spec §9 and the README: flash a door node, set `--print off --log off --telemetry on`,
deploy the door payload, and use GPIO0 (BOOT button) as the door contact. Confirm: open→close
within 5 s = one radio session for both; standalone close = no radio + `queued close` line;
next open = deferred close (earlier ts) then open; keep-alive flush; zero radio on a standalone
close (the power claim). Also reflash both HW nodes for (b)+(c) once porta's `set-forward` +
metric-`ts` ingest sides are built (see `docs/specs/porta-coordination-set-forward.md` and
`docs/specs/porta-coordination-door-timestamp.md`).

---

## Self-review notes (spec → task coverage)

- Spec §2.1 door sub-package → Tasks 4, 9, 10.
- Spec §2.2 / §4 supervisor `gpio-low` + arm-opposite (generic, pure decision + device read) → Tasks 2, 3.
- Spec §2.3 / §5 debounce as host-tested pure logic → Task 5.
- Spec §2.4 / §7 timestamped telemetry affordance → Task 1 (+ porta coordination doc).
- Spec §3 power state machine → Task 7 (`decide-push`), wired in Task 9; "no radio on close" via empty ring (Task 9 pushes nothing) — no supervisor change needed.
- Spec §6 deferred-close queue (RAM Bucket, depth-1, versioned validity) → Task 8 (codec) + Task 9 (RAM I/O).
- Spec §8 pure-vs-device split → pure modules in Tasks 1,2,5,6,7,8; device-only in Tasks 3,9.
- Spec §9 testing → host suites in Tasks 1,2,5,6,7,8; full sweep Task 11; HW acceptance noted above.
- Spec §10 deliverables → all covered (sub-package, pure modules+tests, supervisor change, telemetry `--timestamp`). Sibling examples (`tphv`, `motion`) are explicitly out of scope (separate specs).
```
