# Gateway-Timeout Classification (#16) + Forward-Gate Echo (#15) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Stop shipping expected gateway timeouts as `kind:"panic"` traces (replace with a WARN + a `poll_timeouts` health counter), and echo the resolved forward policy in `node_config` so the gate's state is visible from porta.

**Architecture:** A pure `transient-gateway-error` predicate in `src/transport.toit` classifies the two proven transient signatures; the supervisor's gateway-window catch sites use the SDK's lambda-`--trace` catch form to trace only unexpected errors. The forward echo is a pure wire-mapping in `src/node_config.toit` wired into the existing `node_config` echo gating (`cold or config-changed or reboot-attributed`), with `set-forward` now setting `config-changed`.

**Tech Stack:** Toit (SDK pinned v2.0.0-alpha.192), host tests via `toit tests/<name>_test.toit`, `nodus` Go CLI for flashing, local `porta serve` for the HW outage drill.

**Spec:** `docs/superpowers/specs/2026-06-12-timeout-classification-forward-echo-design.md`

**Branch:** work on `feat/timeout-classification-forward-echo` off `master`; one commit per task.

**Key SDK facts (verified against the pinned SDK):**
- `catch` has a lambda-`--trace` form: `catch --trace=(: | exception trace | <bool>) block` — the block decides whether to print/route the trace, and `catch` returns the exception value (or null). `lib/core/exceptions.toit`.
- `DEADLINE-EXCEEDED-ERROR ::= "DEADLINE_EXCEEDED"` is an ambient core constant.
- Subtle and load-bearing: when an inner `catch` catches while the *task deadline* (an outer `with-timeout`) has expired, the catch tail **re-throws** `DEADLINE_EXCEEDED` instead of returning. So `flush-telemetry_`'s internal catch cannot swallow the always-on `FLUSH-CAP` deadline — it propagates to the outer catch site, which is therefore the single counting point for deadline expiry (no double-count, no double-WARN).

---

### Task 1: `transient-gateway-error` predicate

**Files:**
- Create: `tests/transport_test.toit`
- Modify: `src/transport.toit` (append at end)

- [ ] **Step 1: Write the failing test**

Create `tests/transport_test.toit`:

```toit
// tests/transport_test.toit — pure gateway-error classification (issue #16).
import expect show *
import nodus.transport show transient-gateway-error

main:
  // A with-timeout deadline firing (the core constant's value is "DEADLINE_EXCEEDED").
  expect (transient-gateway-error DEADLINE-EXCEEDED-ERROR)
  // The tftp package's block-retry exhaustion, thrown as a string; prefix-matched so
  // the block number and retry count don't matter.
  expect (transient-gateway-error "TFTP: timed out at block 1 after 12 retries")
  expect (transient-gateway-error "TFTP: timed out at block 0 after 3 retries")
  // Everything else stays unexpected and keeps the trace → kind:"panic" path.
  expect-not (transient-gateway-error "OUT_OF_MEMORY")
  expect-not (transient-gateway-error "TFTP: illegal operation")
  expect-not (transient-gateway-error null)
  expect-not (transient-gateway-error 42)
```

- [ ] **Step 2: Run test to verify it fails**

Run (from the package root): `toit tests/transport_test.toit`
Expected: FAIL — `transient-gateway-error` is not exported by `nodus.transport`.

- [ ] **Step 3: Write minimal implementation**

Append to `src/transport.toit`:

```toit
/**
Whether $e is an expected gateway-window transient — a $with-timeout deadline or the
  tftp package's block-retry exhaustion — i.e. a gateway outage or WiFi stall, not a bug.
The supervisor's gateway-window catch sites degrade these to a WARN plus a health
  counter instead of shipping a FATAL trace as `kind:"panic"` (issue #16); anything
  this predicate rejects keeps the full trace so new failure modes stay loud.
*/
transient-gateway-error e/any -> bool:
  if e == DEADLINE-EXCEEDED-ERROR: return true
  return e is string and e.starts-with "TFTP: timed out"
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/transport_test.toit`
Expected: exits 0, no output (expect-style suite).

- [ ] **Step 5: Commit**

```bash
git add tests/transport_test.toit src/transport.toit
git commit -m "feat(transport): transient-gateway-error predicate (#16)"
```

---

### Task 2: `poll_timeouts` in the report health block

**Files:**
- Modify: `src/report.toit`
- Modify: `tests/report_test.toit`

- [ ] **Step 1: Write the failing test**

In `tests/report_test.toit`, find where the decoded report's `health` map is asserted (it checks `uptime_us`, `wakes`, `reset`, `reset_code`) and add, following the file's existing decode-then-assert idiom:

```toit
  // health.poll_timeouts: cumulative gateway-window timeouts since boot (issue #16).
  // Default 0 when the caller does not thread a counter (deep-sleep callers).
  expect-equals 0 health["poll_timeouts"]
```

and a second build passing the named arg (mirror the existing build-report call shape used in the file, adding `--poll-timeouts=3`):

```toit
  with-timeouts := json.decode (build-report inventory --uptime-us=1 --wakes=2 --reset="power-on" --reset-code=1 --poll-timeouts=3)
  expect-equals 3 with-timeouts["health"]["poll_timeouts"]
```

(Adjust the positional `inventory` variable name to whatever the test file already uses; do not invent a new inventory fixture if one exists.)

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/report_test.toit`
Expected: FAIL — no `poll_timeouts` key / unknown named parameter.

- [ ] **Step 3: Implement**

In `src/report.toit`:
- Add to the `build-report` signature (before `--node-config`): `--poll-timeouts/int=0`
- Change the health literal to:

```toit
    "health": {"uptime_us": uptime-us, "wakes": wakes, "reset": reset, "reset_code": reset-code, "poll_timeouts": poll-timeouts},
```

- Extend the Toitdoc's health enumeration: `"health":{uptime_us,wakes,reset,reset_code,poll_timeouts}` and add a sentence: `$poll-timeouts is the cumulative count of expected gateway-window transients (deadline / TFTP retry exhaustion) degraded to WARN since boot — 0 from deep-sleep callers, whose failed polls never deliver a report anyway.`

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/report_test.toit`
Expected: exits 0.

- [ ] **Step 5: Commit**

```bash
git add src/report.toit tests/report_test.toit
git commit -m "feat(report): health.poll_timeouts counter field (#16)"
```

---

### Task 3: supervisor catch-site classification (#16)

`src/supervisor.toit` imports `esp32` and is not host-testable; the checks here are `toit analyze` plus the HW task at the end. Line numbers are pre-change anchors — re-locate by the quoted code, not the number.

**Files:**
- Modify: `src/supervisor.toit` (five sites + import)

- [ ] **Step 1: Import the predicate**

Find the existing `import .transport show ...` line and add `transient-gateway-error` to its show list.

- [ ] **Step 2: Rework `flush-telemetry_` (~`:610`) to classify and return**

Replace the whole function body's outer `catch --trace:` wrapper so the function becomes (body inside the catch is unchanged — keep it verbatim):

```toit
flush-telemetry_ bucket/storage.Bucket id/string gw/GatewayConfig --due/Map?=null -> bool:
  e := catch --trace=(: | ex _ | not transient-gateway-error ex):
    tclient := TelemetryServiceClient
    // ... existing body unchanged ...
  if e == null: return false
  if transient-gateway-error e:
    log.warn "telemetry flush hit gateway timeout" --tags={"err": "$e"}
    return true
  return false
```

Update its Toitdoc: replace "any failure is traced" with "an unexpected failure is traced; an expected gateway transient (deadline / TFTP retry exhaustion, $transient-gateway-error) is degraded to a WARN and reported via the return value". Document the return: "Returns whether an expected gateway transient was degraded. NB an expired *outer* deadline (the always-on FLUSH-CAP) re-throws out of the internal catch by SDK catch semantics, so the always-on caller counts that case itself."

- [ ] **Step 3: Rework the always-on poll site (`run-always-on`, ~`:400`)**

Add `poll-timeouts := 0` next to the existing `last-ship := ...` declaration. Replace:

```toit
    catch --trace:
      with-timeout POLL-CAP:
        max-asleep-s = poll-and-reconcile bucket inventory id max-asleep-s store gw --cold=false --loop-sleep-s=loop-sleep-s
        store.last-poll-us = clock-us
```

with:

```toit
    // Trace only unexpected errors; an expected gateway transient (outage / WiFi
    // stall) degrades into the next window as a WARN + poll_timeouts tick (#16).
    poll-e := catch --trace=(: | ex _ | not transient-gateway-error ex):
      with-timeout POLL-CAP:
        max-asleep-s = poll-and-reconcile bucket inventory id max-asleep-s store gw --cold=false --loop-sleep-s=loop-sleep-s --poll-timeouts=poll-timeouts
        store.last-poll-us = clock-us
    if poll-e != null and transient-gateway-error poll-e:
      poll-timeouts++
      log.warn "poll window timed out" --tags={"err": "$poll-e"}
```

- [ ] **Step 4: Rework the always-on flush site (~`:410`)**

Replace:

```toit
    catch --trace:
      with-timeout FLUSH-CAP:
```

(and the call `flush-telemetry_ bucket id gw --due=due` inside it) with:

```toit
    flush-transient := false
    flush-e := catch --trace=(: | ex _ | not transient-gateway-error ex):
      with-timeout FLUSH-CAP:
        // ... existing cadence body unchanged ...
        flush-transient = flush-telemetry_ bucket id gw --due=due
    // Count once here: a TFTP transient inside the flush surfaces via the return
    // value; an expired FLUSH-CAP re-throws out of flush's internal catch (SDK catch
    // deadline semantics) and surfaces as flush-e — never both. flush already WARNed
    // for the former, so only the deadline path logs here.
    if flush-e != null and transient-gateway-error flush-e:
      poll-timeouts++
      log.warn "flush window timed out" --tags={"err": "$flush-e"}
    else if flush-transient:
      poll-timeouts++
```

- [ ] **Step 5: Rework the deep-sleep poll site (~`:124`)**

Replace:

```toit
    catch --trace:
      max-asleep-s = poll-and-reconcile bucket inventory id max-asleep-s store gw --cold=cold
      store.last-poll-us = now
```

with:

```toit
    // Never strand the node awake on a transient failure: degrade and still sleep.
    // A failed poll delivers no report, so there is no counter to thread here —
    // classification only stops the kind:"panic" blob (#16).
    poll-e := catch --trace=(: | ex _ | not transient-gateway-error ex):
      max-asleep-s = poll-and-reconcile bucket inventory id max-asleep-s store gw --cold=cold
      store.last-poll-us = now
    if poll-e != null and transient-gateway-error poll-e:
      log.warn "poll failed on gateway timeout" --tags={"err": "$poll-e"}
```

(Keep the existing "Never strand…" comment replaced by the version above; deep-sleep's bare `flush-telemetry_ bucket id gw` call at ~`:154` needs no change — the reworked function WARNs internally and the return value is ignorable.)

- [ ] **Step 6: Thread the counter through `poll-and-reconcile` (~`:200`)**

- Signature: add `--poll-timeouts/int=0` after `--loop-sleep-s/int?=null`.
- The `build-report` call (~`:293`): add `--poll-timeouts=poll-timeouts`.
- Toitdoc: add "$poll-timeouts is the always-on loop's cumulative transient-timeout count, echoed in the report's health block; deep-sleep callers omit it (a failed poll never reports)."

- [ ] **Step 7: Analyze**

Run: `toit analyze src/supervisor.toit`
Expected: no errors. (`toit analyze` type-checks without producing an image.)

- [ ] **Step 8: Commit**

```bash
git add src/supervisor.toit
git commit -m "fix(supervisor): degrade expected gateway timeouts to WARN + poll_timeouts (#16)"
```

---

### Task 4: forward-policy wire echo in `build-node-config` (#15)

**Files:**
- Modify: `src/node_config.toit`
- Modify: `tests/node_config_test.toit`

- [ ] **Step 1: Write the failing test**

In `tests/node_config_test.toit`, extend the import of `nodus.node_config` if needed (it already shows `build-node-config`) and add `import nodus.forward_policy show resolve-forward-policy default-forward-policy` plus, following the file's existing build-node-config assertions:

```toit
  // forward echo (#15): resolved policy → wire form, int level → token, every_s through.
  fwd := resolve-forward-policy {
    "print": {"on": true},
    "log": {"on": true, "level": "error"},
    "telemetry": {"on": false, "every_s": 300},
  }
  cfg := build-node-config --mode="always-on" --cadence-s=60 --min-awake-s=5 --max-awake-s=20 --name="fwkb" --forward=fwd
  expect-equals true cfg["forward"]["print"]["on"]
  expect-not (cfg["forward"]["print"].contains "level")
  expect-equals true cfg["forward"]["log"]["on"]
  expect-equals "error" cfg["forward"]["log"]["level"]   // Int 4 → wire token.
  expect-equals false cfg["forward"]["telemetry"]["on"]
  expect-equals 300 cfg["forward"]["telemetry"]["every_s"]
  expect-not (cfg["forward"]["log"].contains "every_s")

  // The unprovisioned default echoes all-off — a silently-off gate becomes visible.
  dflt := build-node-config --mode="always-on" --cadence-s=60 --min-awake-s=5 --max-awake-s=20 --name=null --forward=default-forward-policy
  expect-equals false dflt["forward"]["print"]["on"]
  expect-equals false dflt["forward"]["log"]["on"]
  expect-equals "warn" dflt["forward"]["log"]["level"]
  expect-equals false dflt["forward"]["telemetry"]["on"]

  // No --forward (legacy callers) → no key.
  bare := build-node-config --mode="always-on" --cadence-s=60 --min-awake-s=5 --max-awake-s=20 --name=null
  expect-not (bare.contains "forward")
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/node_config_test.toit`
Expected: FAIL — unknown named parameter `--forward`.

- [ ] **Step 3: Implement**

In `src/node_config.toit`:

- Add to the imports: `import .forward_policy show level-token` (no cycle: `forward_policy` imports only `log.level` and `system.storage`).
- Add the pure mapper above `build-node-config`:

```toit
/**
Maps a resolved forward policy (int log level, see forward_policy.resolve-forward-policy)
  to its wire echo form: per-stream `{"on": bool}` plus a lowercase `level` token where
  the stream has a min-level and `every_s` passthrough where set (issue #15).
*/
forward-echo_ policy/Map -> Map:
  out := {:}
  policy.do: | stream/string spec/Map |
    entry := {"on": spec["on"]}
    level := spec.get "level"
    if level != null: entry["level"] = level-token level
    every := spec.get "every_s"
    if every != null: entry["every_s"] = every
    out[stream] = entry
  return out
```

- `build-node-config`: add `--forward/Map?=null` to the signature and, before the `if name != null:` line:

```toit
  if forward != null: cfg["forward"] = forward-echo_ forward
```

- Toitdoc: add "$forward is the *resolved* forwarding policy to echo (null omits the block); it is echoed in wire form so the gateway can display the gate's state — a silently-off gate is otherwise invisible from porta (issue #15)."

- [ ] **Step 4: Run tests to verify they pass**

Run: `toit tests/node_config_test.toit && toit tests/forward_policy_test.toit`
Expected: both exit 0.

- [ ] **Step 5: Commit**

```bash
git add src/node_config.toit tests/node_config_test.toit
git commit -m "feat(node_config): echo resolved forward policy in node_config (#15)"
```

---

### Task 5: supervisor wiring for the forward echo (#15)

**Files:**
- Modify: `src/supervisor.toit` (two one-line sites)

- [ ] **Step 1: set-forward marks the echo pending**

At the `command.is-set-forward` branch in `poll-and-reconcile` (~`:237`):

```toit
      else if command.is-set-forward:
        policy := resolve-forward-policy command.args
        save-forward-policy bucket policy
        config-changed = true  // Re-echo node_config so the gateway view flips this report (#15).
        print "supervisor: forward policy updated"
```

- [ ] **Step 2: thread the policy into the echo build**

At the `build-node-config` call (~`:287`), add:

```toit
          --forward=(load-forward-policy bucket)
```

(`load-forward-policy` is already imported and used by `flush-telemetry_`; if the `import .forward_policy show ...` line lists symbols explicitly, confirm it is present.)

- [ ] **Step 3: Analyze**

Run: `toit analyze src/supervisor.toit`
Expected: no errors.

- [ ] **Step 4: Commit**

```bash
git add src/supervisor.toit
git commit -m "feat(supervisor): set-forward re-echoes node_config with forward policy (#15)"
```

---

### Task 6: full host suite

- [ ] **Step 1: Run every host test**

Per the project's host-test gotcha (service-touching tests can hang), run under `timeout`:

```bash
for f in tests/*_test.toit; do timeout 60 toit "$f" >/dev/null 2>&1 && echo "PASS $f" || echo "FAIL $f"; done
```

Expected: `PASS` for all suites. Investigate any FAIL before proceeding (do not commit on red).

- [ ] **Step 2: Commit (only if anything was fixed)**

No commit if green with no changes.

---

### Task 7: docs + porta coordination brief

**Files:**
- Create: `docs/specs/porta-coordination-forward-echo.md`
- Modify: `docs/RELIABILITY.md` and/or `docs/ARCHITECTURE.md` — only where they currently describe (a) the forwarding gate or (b) the report health block; grep for `node_config`, `health`, `set-forward` and update those passages to mention `forward` and `poll_timeouts`. No new sections.

- [ ] **Step 1: Write the porta brief**

`docs/specs/porta-coordination-forward-echo.md`, following the structure of `docs/specs/porta-coordination-loop-sleep.md`:

- **What changed node-side:** `node_config` gains a `forward` block (resolved policy, wire form — example JSON from the spec); echo triggers now include a successful `set-forward`. Report `health` gains `poll_timeouts` (int, cumulative since boot; only meaningfully non-zero for always-on nodes).
- **What porta must do:** nothing to persist/serve (`node_config` and `health` are stored verbatim — verified against `internal/handler/handler.go` `writeReport`). PROTOCOL.md is porta-owned: please add the `forward` field shape and `health.poll_timeouts` to §report.
- **Suggested (optional) display:** per-stream on/off badge in node detail / `porta monitor`; surfacing `poll_timeouts` next to `last_seen` distinguishes "node up but couldn't reach gateway" from "node down".
- **Relation to porta #17:** `kind:"panic"` stays allowlisted; the flood was node-side and stops with this firmware (nodus #16).

- [ ] **Step 2: Commit**

```bash
git add docs/specs/porta-coordination-forward-echo.md docs/RELIABILITY.md docs/ARCHITECTURE.md
git commit -m "docs: forward-echo + poll_timeouts notes; porta coordination brief (#15 #16)"
```

---

### Task 8: HW acceptance on fwkb (attached on /dev/ttyUSB0)

Uses a **local** porta so the outage is controllable. The production gateway is `192.168.0.176`; the dev box is `.175`. WiFi creds are in gitignored `docs/secrets.md` — never echo them (pass via shell variables read from the file).

- [ ] **Step 1: Start a local gateway**

```bash
cd ~/workspaceToit/porta && go build -o porta ./cmd/porta && ./porta serve --db /tmp/porta-accept.db
```

(Leave running in the background; API on `:6970`, node UDP on `:6969`.)

- [ ] **Step 2: Flash fwkb pointed at the local gateway**

From the nodus repo root, with `SSID`/`PSK` read from `docs/secrets.md`:

```bash
nodus flash --port /dev/ttyUSB0 --gateway 192.168.0.175 --ssid "$SSID" --psk "$PSK"
```

NVS is preserved (stays always-on, keeps the clock inventory).

- [ ] **Step 3: Confirm normal polling + forward echo trigger**

- Watch serial: `jag monitor --port /dev/ttyUSB0` (attaching resets the board — that's fine and gives a fresh boot line: expect `ALWAYS-ON (loop_sleep_s=60s, ...)`).
- Enqueue a set-forward: `curl -s -X POST localhost:6970/api/nodes/30aea41a6208/commands -d '{"verb":"set-forward","args":{"log":{"on":true,"level":"warn"}}}'`
- Within ~2 loop iterations: `curl -s localhost:6970/api/nodes/30aea41a6208 | python3 -m json.tool` shows `node_config.forward` with `log.on == true`, `print`/`telemetry` off. **#15 pass.**

- [ ] **Step 4: Outage drill**

- Kill the local porta (Ctrl-C / kill). Wait ≥3 loop iterations (~3–4 min) watching serial.
- Expected on serial: `WARN: poll window timed out` lines (and possibly flush WARNs); **no** `EXCEPTION`/trace dumps.
- Restart `./porta serve --db /tmp/porta-accept.db`. Within ~2 iterations check:
  - `curl -s localhost:6970/api/nodes/30aea41a6208/telemetry?limit=5000` → **zero new `kind:"panic"` rows** from the drill window (the WARNs may appear as `kind:"log"` rows since the log gate is on — that's correct and bounded).
  - Node detail report → `health.poll_timeouts ≥ 3`. **#16 pass.**

- [ ] **Step 5: Persistence spot-check**

- Commanded reboot: `curl -s -X POST localhost:6970/api/nodes/30aea41a6208/commands -d '{"verb":"reboot"}'`
- After the reboot wake: `node_config.forward` still echoes `log.on == true` (persisted policy, re-echo on commanded reboot), and `health.poll_timeouts` is back to 0 (since-boot counter). 

- [ ] **Step 6: Restore fwkb to the production gateway**

```bash
nodus flash --port /dev/ttyUSB0 --gateway 192.168.0.176 --ssid "$SSID" --psk "$PSK"
```

Confirm it reappears at `http://192.168.0.176:6970/api/nodes` and the clock runs (serial or gateway `apps` block).

- [ ] **Step 7: Record results**

Append the acceptance evidence (serial lines, API snippets) to the issues: `gh issue comment 16` and `gh issue comment 15`. Do not close yet — merge first.

---

### Task 9: merge + close

- [ ] **Step 1:** Run the full host suite once more (Task 6 command). Expected: all PASS.
- [ ] **Step 2:** Use the superpowers:finishing-a-development-branch skill: merge `feat/timeout-classification-forward-echo` into `master`, push.
- [ ] **Step 3:** Close #16 and #15 with a one-line pointer to the HW evidence comments. Note in the close that porta's PROTOCOL.md addition is tracked by the coordination brief.
