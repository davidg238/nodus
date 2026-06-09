# Writeable always-on `loop_sleep_s` — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make the always-on loop sleep (`loop_sleep_s`) settable via `set-mode` — stored in NVS, bounded, echoed, CLI-flagged — with the HW watchdog budget tracking the value.

**Architecture:** Add `loop_sleep_s` as a stored NVS knob (default 60 s, cap 600 s). `validate-set-mode`/`apply-set-mode` gain the optional always-on knob; `run-always-on` reads it each loop and re-derives the watchdog budget when it changes (Option C — see the [design spec](../../specs/2026-06-09-writeable-loop-sleep-design.md)). `nodus mode always-on --sleep <dur>` carries it; porta relays it.

**Tech Stack:** Toit (firmware, `src/`), Toit host tests (`tests/`), Go (CLI, `tool/cli/`), porta (Go, separate repo — contract only here).

**Read first:** the [design spec](../../specs/2026-06-09-writeable-loop-sleep-design.md) (esp. the watchdog options A/B/C).

---

## File structure

| File | Change |
|---|---|
| `src/node_config.toit` | new consts `LOOP-SLEEP-KEY`/`DEFAULT-LOOP-SLEEP-S`/`MAX-LOOP-SLEEP-S` + pure `watchdog-budget-ms` helper; always-on validate + apply |
| `src/supervisor.toit` | drop `LOOP-SLEEP-S`/`LOOP-SLEEP` consts; echo + loop read NVS `loop_sleep_s`; watchdog budget tracks it |
| `tests/node_config_test.toit` | cover the helper + always-on validate |
| `tool/cli/mode.go` | `--sleep` flag → `loop_sleep_s` arg (cap-checked client-side) |
| `tool/cli/mode_test.go` | cover `buildSetModeArgs` always-on sleep |
| `docs/NODE-LIFECYCLE.md`, `docs/CLI.md`, `docs/RELIABILITY.md` | reflect the now-stored knob + watchdog |
| **porta** (separate repo) | inbound `set-mode` `loop_sleep_s` + `PROTOCOL.md` — Task 7 contract |

---

## Task 0: Spike — is `esp32.watchdog-init` safe to re-call mid-run?

The recommended design (Option C) re-inits the watchdog when `loop_sleep_s` changes. Confirm the SDK allows it before building on it.

**Files:** none (throwaway probe).

- [ ] **Step 1: Probe on hardware**

Build a tiny throwaway that calls `esp32.watchdog-init --ms=20000`, feeds it a few times, then calls `esp32.watchdog-init --ms=60000` again and keeps feeding for ~90 s. Flash to fwkb (`nodus flash`), watch `nodus monitor` / serial.
Expected: no reset, no error — the second `watchdog-init` simply re-arms the timer.

- [ ] **Step 2: Decide**

If re-init is clean → implement **Option C** (Tasks 4). If it resets oddly or errors → implement **Option A** instead (derive the budget once at `run-always-on` start from the stored value, drop the per-iteration re-init; a `loop_sleep_s` change then applies on next reboot). Record the choice in a comment at the top of `run-always-on`. **The rest of this plan assumes Option C; the only affected task is Task 4.**

---

## Task 1: Config consts + pure watchdog-budget helper

**Files:**
- Modify: `src/node_config.toit` (after `DEFAULT-MAX-AWAKE-S`, ~line 27)
- Test: `tests/node_config_test.toit`

- [ ] **Step 1: Write the failing test**

Add to `tests/node_config_test.toit` (and register `test-watchdog-budget` in `main`):

```toit
test-watchdog-budget:
  // 60s sleep + caps (15+30+10+20) + margin 30 = 165s
  expect-equals 165_000 (watchdog-budget-ms 60 --link=15 --poll=30 --stop=10 --flush=20 --margin=30)
  // 300s sleep → 405s
  expect-equals 405_000 (watchdog-budget-ms 300 --link=15 --poll=30 --stop=10 --flush=20 --margin=30)
```

- [ ] **Step 2: Run it — expect failure**

Run: `toit tests/node_config_test.toit`
Expected: FAIL — `watchdog-budget-ms` undefined.

- [ ] **Step 3: Add the consts + helper**

In `src/node_config.toit`, after `DEFAULT-MAX-AWAKE-S ::= 20`:

```toit
/** NVS key: always-on loop sleep (seconds) — the control-plane check-in cadence. */
LOOP-SLEEP-KEY ::= "loop_sleep_s"
/** Default always-on loop sleep (seconds) when $LOOP-SLEEP-KEY is unprovisioned. */
DEFAULT-LOOP-SLEEP-S ::= 60
/** Upper bound on a settable always-on loop sleep (seconds); caps the HW-watchdog budget. */
MAX-LOOP-SLEEP-S ::= 600

/**
The HW-watchdog timeout (ms) for an always-on loop sleeping $loop-sleep-s seconds:
  the longest legitimate feed gap — a full loop sleep plus every per-step cap — plus
  margin. Pure so the supervisor's derived budget is host-testable.
*/
watchdog-budget-ms loop-sleep-s/int --link/int --poll/int --stop/int --flush/int --margin/int -> int:
  return (loop-sleep-s + link + poll + stop + flush + margin) * 1000
```

- [ ] **Step 4: Run it — expect pass**

Run: `toit tests/node_config_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/node_config.toit tests/node_config_test.toit
git commit -m "feat(config): loop_sleep_s consts + pure watchdog-budget helper"
```

---

## Task 2: `validate-set-mode` accepts an optional always-on `loop_sleep_s`

**Files:**
- Modify: `src/node_config.toit` (`validate-set-mode`, ~line 54-66)
- Test: `tests/node_config_test.toit`

- [ ] **Step 1: Write the failing test**

Add to `test-validate-set-mode` in `tests/node_config_test.toit`:

```toit
  // always-on: loop_sleep_s optional + bounded (0 < v <= MAX-LOOP-SLEEP-S).
  expect-null     (validate-set-mode {"mode": "always-on"})
  expect-null     (validate-set-mode {"mode": "always-on", "loop_sleep_s": 300})
  expect-null     (validate-set-mode {"mode": "always-on", "loop_sleep_s": MAX-LOOP-SLEEP-S})
  expect-not-null (validate-set-mode {"mode": "always-on", "loop_sleep_s": 0})
  expect-not-null (validate-set-mode {"mode": "always-on", "loop_sleep_s": MAX-LOOP-SLEEP-S + 1})
  expect-not-null (validate-set-mode {"mode": "always-on", "loop_sleep_s": "x"})
```

- [ ] **Step 2: Run it — expect failure**

Run: `toit tests/node_config_test.toit`
Expected: FAIL — `validate-set-mode {"mode":"always-on","loop_sleep_s":0}` returns null (no check yet).

- [ ] **Step 3: Implement**

Replace the always-on early-return in `validate-set-mode` (currently `if mode == POWER-MODE-ALWAYS-ON: return null  // No settable knobs in v1.`):

```toit
  if mode == POWER-MODE-ALWAYS-ON:
    loop-sleep := args.get "loop_sleep_s"
    if loop-sleep != null:
      if loop-sleep is not int or loop-sleep <= 0: return "loop_sleep_s must be a positive int"
      if loop-sleep > MAX-LOOP-SLEEP-S: return "loop_sleep_s must be <= $MAX-LOOP-SLEEP-S"
    return null
```

- [ ] **Step 4: Run it — expect pass**

Run: `toit tests/node_config_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/node_config.toit tests/node_config_test.toit
git commit -m "feat(config): validate optional always-on loop_sleep_s knob"
```

---

## Task 3: `apply-set-mode` stores always-on `loop_sleep_s`

`apply-set-mode`/`apply-set-name` are thin NVS writers and (like today) are verified by compile + the HW acceptance, not a unit test — `validate` + `build-node-config` carry the host coverage. Keep that pattern.

**Files:**
- Modify: `src/node_config.toit` (`apply-set-mode`, ~line 76-84)

- [ ] **Step 1: Implement**

Replace the trailing comment-only always-on branch in `apply-set-mode`:

```toit
apply-set-mode bucket/storage.Bucket args/Map -> none:
  mode := args["mode"]
  bucket[MODE-KEY] = mode
  if mode == POWER-MODE-DEEP-SLEEP:
    bucket[MAX-AWAKE-KEY] = args["max_awake_s"]
    bucket[MAX-ASLEEP-KEY] = args["max_asleep_s"]
    min-awake := args.get "min_awake_s"
    if min-awake != null: bucket[MIN-AWAKE-KEY] = min-awake
  else:
    // always-on: store loop_sleep_s when provided; absent leaves the stored value / default.
    loop-sleep := args.get "loop_sleep_s"
    if loop-sleep != null: bucket[LOOP-SLEEP-KEY] = loop-sleep
```

- [ ] **Step 2: Compile-check + run the suite**

Run: `toit tests/node_config_test.toit`
Expected: PASS (compiles; existing tests unaffected).

- [ ] **Step 3: Commit**

```bash
git add src/node_config.toit
git commit -m "feat(config): apply-set-mode stores always-on loop_sleep_s"
```

---

## Task 4: Supervisor — echo + loop read NVS `loop_sleep_s`; watchdog tracks it (Option C)

No host test (HW path); verified by compile + Task 0's spike + the Task 8 HW acceptance.

**Files:**
- Modify: `src/supervisor.toit` (consts ~40-77; `poll-and-reconcile` cadence ternary ~279; `run-always-on` 369-409)

- [ ] **Step 1: Drop the fixed-sleep consts**

In `src/supervisor.toit` remove `LOOP-SLEEP-S ::= 60` (line 54) and `LOOP-SLEEP ::= Duration --s=LOOP-SLEEP-S` (line 77). `DEFAULT-LOOP-SLEEP-S`/`MAX-LOOP-SLEEP-S`/`watchdog-budget-ms` now arrive via the existing `import .node_config show *`. Also delete the compile-time `WD-TIMEOUT-MS ::= (...) * 1000` (line 73) — it becomes a runtime value.

- [ ] **Step 2: Echo the stored value**

In `poll-and-reconcile`, change the `cadence-s` ternary (~line 279):

```toit
      cadence-s := power-mode == POWER-MODE-ALWAYS-ON
          ? (bucket.get LOOP-SLEEP-KEY --if-absent=: DEFAULT-LOOP-SLEEP-S)
          : max-asleep-s
```

- [ ] **Step 3: Loop reads the value; watchdog tracks it**

Rewrite `run-always-on`'s prologue + loop (lines 369-409). The watchdog budget is derived from the current `loop_sleep_s` and re-armed when it changes:

```toit
run-always-on bucket/storage.Bucket inventory/Inventory id/string max-asleep-s/int store/ScheduleStore gw/GatewayConfig -> none:
  // Option C (see plan Task 0): the watchdog budget tracks loop_sleep_s and is
  // re-armed when set-mode changes it, so a longer sleep can't trip the watchdog.
  loop-sleep-s := bucket.get LOOP-SLEEP-KEY --if-absent=: DEFAULT-LOOP-SLEEP-S
  wd-ms := watchdog-budget-ms loop-sleep-s --link=LINK-CAP-S --poll=POLL-CAP-S --stop=STOP-CAP-S --flush=FLUSH-CAP-S --margin=WD-MARGIN-S
  print "supervisor: ALWAYS-ON (loop_sleep_s=$(loop-sleep-s)s, wd timeout $(wd-ms)ms)"
  esp32.watchdog-init --ms=wd-ms
  network := net.open
  wd := WatchdogServiceProvider
  wd.install

  managed := start-installed-managed inventory
  arm-wakeups inventory
  managed.do: | name/string c/containers.Container | wd.track name c.gid

  last-ship := {"print": 0, "log": 0, "telemetry": 0}
  while true:
    // Pick up a set-mode change to loop_sleep_s and re-arm the watchdog before feeding.
    new-sleep := bucket.get LOOP-SLEEP-KEY --if-absent=: DEFAULT-LOOP-SLEEP-S
    if new-sleep != loop-sleep-s:
      loop-sleep-s = new-sleep
      esp32.watchdog-init --ms=(watchdog-budget-ms loop-sleep-s --link=LINK-CAP-S --poll=POLL-CAP-S --stop=STOP-CAP-S --flush=FLUSH-CAP-S --margin=WD-MARGIN-S)
      print "supervisor: loop_sleep_s → $(loop-sleep-s)s"
    esp32.watchdog-reset
    catch --trace:
      with-timeout POLL-CAP:
        max-asleep-s = poll-and-reconcile bucket inventory id max-asleep-s store gw --cold=false
        store.last-poll-us = clock-us
    reconcile-managed_ wd managed inventory
    sweep-watchdog wd managed inventory
    catch --trace:
      with-timeout FLUSH-CAP:
        now-us := clock-us
        policy := load-forward-policy bucket
        due := {:}
        ["print", "log", "telemetry"].do: | s/string |
          if stream-due policy[s] --now-us=now-us --last-us=last-ship[s]:
            due[s] = true
            last-ship[s] = now-us
        flush-telemetry_ bucket id gw --due=due
    sleep (Duration --s=loop-sleep-s)
```

(If Task 0 chose Option A: keep the prologue, drop the in-loop `new-sleep`/re-init block, keep `sleep (Duration --s=loop-sleep-s)`.)

- [ ] **Step 4: Compile-check the whole supervisor**

Run: `toit compile -o /dev/null src/supervisor.toit`
Expected: compiles (no references to the removed `LOOP-SLEEP`/`LOOP-SLEEP-S`/`WD-TIMEOUT-MS`).
Also run the host suite to confirm nothing else broke: `toit tests/node_config_test.toit && toit tests/report_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/supervisor.toit
git commit -m "feat(supervisor): always-on loop_sleep_s from NVS; watchdog tracks it"
```

---

## Task 5: CLI — `nodus mode always-on --sleep <dur>`

**Files:**
- Modify: `tool/cli/mode.go`
- Test: `tool/cli/mode_test.go`

- [ ] **Step 1: Write the failing test**

Add to `tool/cli/mode_test.go`:

```go
func TestBuildSetModeAlwaysOnSleep(t *testing.T) {
	// sleep set → loop_sleep_s present
	a, err := buildSetModeArgs("always-on", 0, 0, 0, 300)
	if err != nil {
		t.Fatal(err)
	}
	if a["loop_sleep_s"] != 300 {
		t.Fatalf("loop_sleep_s = %v, want 300", a["loop_sleep_s"])
	}
	// sleep omitted → field absent
	a2, _ := buildSetModeArgs("always-on", 0, 0, 0, 0)
	if _, ok := a2["loop_sleep_s"]; ok {
		t.Fatal("loop_sleep_s should be omitted when --sleep unset")
	}
	// over cap → error
	if _, err := buildSetModeArgs("always-on", 0, 0, 0, maxLoopSleepS+1); err == nil {
		t.Fatal("expected cap error")
	}
	// --sleep with deep-sleep → error
	if _, err := buildSetModeArgs("deep-sleep", 0, 20, 300, 60); err == nil {
		t.Fatal("expected error: --sleep is for always-on")
	}
}
```

- [ ] **Step 2: Run it — expect failure**

Run: `cd tool && go test ./cli/ -run TestBuildSetModeAlwaysOnSleep -v`
Expected: FAIL — `buildSetModeArgs` takes 4 args, not 5; `maxLoopSleepS` undefined.

- [ ] **Step 3: Implement — extend `buildSetModeArgs` + the flag**

In `tool/cli/mode.go`, add the cap const and the `loopSleep` param:

```go
// maxLoopSleepS mirrors src/node_config.toit MAX-LOOP-SLEEP-S (client-side fail-fast).
const maxLoopSleepS = 600

func buildSetModeArgs(mode string, minAwake, maxAwake, maxAsleep, loopSleep int) (map[string]any, error) {
	switch mode {
	case "always-on":
		args := map[string]any{"mode": "always-on"}
		if loopSleep > 0 {
			if loopSleep > maxLoopSleepS {
				return nil, fmt.Errorf("--sleep (%d) must be <= %d seconds", loopSleep, maxLoopSleepS)
			}
			args["loop_sleep_s"] = loopSleep
		}
		return args, nil
	case "deep-sleep":
		if loopSleep > 0 {
			return nil, fmt.Errorf("--sleep is for always-on; deep-sleep cadence is --max-asleep")
		}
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
```

In `newModeCmd`, add the `sleep` var + flag + parse, and pass it through:

```go
	var device, minAwake, maxAwake, maxAsleep, sleep string
	// ... inside RunE, after the maxAsleep parse:
		sl, err := parseOptDurationSeconds(sleep)
		if err != nil {
			return fmt.Errorf("--sleep: %w", err)
		}
		modeArgs, err := buildSetModeArgs(args[0], int(mn), int(mx), int(as), int(sl))
	// ... with the other flags:
	cmd.Flags().StringVar(&sleep, "sleep", "", "always-on loop sleep, jag-style duration (e.g. 60s, 5m; optional)")
```

(`waitConverge` already matches every field in `modeArgs`, so it will confirm `loop_sleep_s` with no change.)

- [ ] **Step 4: Run tests — expect pass**

Run: `cd tool && go test ./cli/ -run TestBuildSetMode -v`
Expected: PASS (both the existing and the new case).

- [ ] **Step 5: Full Go suite + commit**

Run: `cd tool && go test ./...`
Expected: PASS.

```bash
git add tool/cli/mode.go tool/cli/mode_test.go
git commit -m "feat(cli): nodus mode always-on --sleep sets loop_sleep_s"
```

---

## Task 6: Docs

**Files:**
- Modify: `docs/NODE-LIFECYCLE.md`, `docs/CLI.md`, `docs/RELIABILITY.md`

- [ ] **Step 1: NODE-LIFECYCLE.md config table**

The `loop_sleep_s` row is no longer "wire-only / not stored". Update it: NVS key `"loop_sleep_s"`, symbols `LOOP-SLEEP-KEY` (key) · `DEFAULT-LOOP-SLEEP-S` (default 60) · cap `MAX-LOOP-SLEEP-S` (600), Default `60`, Set by `set-mode`. Update the intro line that calls it "the one wire-only field" — now **every** stored field is wire == NVS, full stop. Update the §"Symbol convention" note (it predicted this: "Under §G it becomes stored and gains `LOOP-SLEEP-KEY` · `DEFAULT-LOOP-SLEEP-S`").

- [ ] **Step 2: CLI.md**

In the `## nodus mode` section, add the `--sleep` flag row (always-on only, jag-style duration, optional) and an example: `nodus mode always-on -d <node> --sleep 5m`.

- [ ] **Step 3: RELIABILITY.md watchdog note**

The HW-watchdog row / "Hardware watchdog" prose says the budget is a fixed derived 165 s. Update: it's derived from the **current `loop_sleep_s`** (default 60 s → 165 s) and re-armed when `loop_sleep_s` changes, bounded by `MAX-LOOP-SLEEP-S` (600 s → ~705 s worst case).

- [ ] **Step 4: Commit**

```bash
git add docs/NODE-LIFECYCLE.md docs/CLI.md docs/RELIABILITY.md
git commit -m "docs: settable always-on loop_sleep_s (NVS knob + watchdog tracking)"
```

---

## Task 7: porta contract (separate repo — portaClaude fleshes)

Hand-off brief, not implemented here. nodus emits/accepts; porta transports.

- [ ] **Inbound `set-mode`** — porta's set-mode command path must accept an optional `loop_sleep_s` for always-on and validate `0 < loop_sleep_s <= 600` (fail-fast; the node re-validates authoritatively). It originates nothing — just relays the knob onto the command queue.
- [ ] **`PROTOCOL.md`** — document the always-on `set-mode` knob: `{"mode":"always-on", "loop_sleep_s"?: int}` (1..600 s, optional; omitted = leave unchanged). Echo parse + liveness already consume `loop_sleep_s` — no change.

---

## Task 8: HW acceptance (after Tasks 1-7 land)

- [ ] Reflash a node, `nodus mode always-on -d N --sleep 5m` → `converged ✓`; porta `node_config.loop_sleep_s == 300`; serial shows `loop_sleep_s=300s, wd timeout 405000ms`.
- [ ] `nodus mode always-on -d N --sleep 20m` → rejected (cap).
- [ ] `nodus mode always-on -d N` (no `--sleep`) → mode set, stored sleep unchanged.

---

## Self-review notes

- **Spec coverage:** consts+helper (T1), validate (T2), apply (T3), supervisor echo+loop+watchdog (T4), CLI flag (T5), docs (T6), porta contract (T7), acceptance (T8) — all spec sections mapped. Watchdog options A/B/C resolved by the T0 spike gate.
- **Type consistency:** `watchdog-budget-ms loop-sleep-s --link --poll --stop --flush --margin` used identically in T1 (def), T4 (two call sites). `buildSetModeArgs(mode, minAwake, maxAwake, maxAsleep, loopSleep)` consistent across T5 def + test + call site. `LOOP-SLEEP-KEY`/`DEFAULT-LOOP-SLEEP-S`/`MAX-LOOP-SLEEP-S` defined T1, used T2/T4; `maxLoopSleepS` (Go mirror) T5.
- **`apply-set-mode`** deliberately not unit-tested (matches the existing untested-thin-writer pattern; covered by T8 HW acceptance).
