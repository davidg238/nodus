# nodus Panic Capture Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Forward each uncaught payload exception ("panic") from the node to the gateway as a `kind:"panic"` telemetry entry, with a drop-resistant buffer so a root-cause panic survives a later log flood.

**Architecture:** A new `TraceServiceProvider` registers for the Toit system trace service (`system.api.trace`) in the supervisor's already-early remoting process, sharing that process's `TelemetryBuffer`. On a trace it base64-encodes the raw bytes, appends `{"kind":"panic","text":<b64>}`, and returns the message so the system still prints to serial. The existing `flush-telemetry_` ships it on the `data?id=` path when `set-console` is on. The buffer's eviction policy is changed to prefer dropping non-panic entries at capacity.

**Tech Stack:** Toit (SDK pinned `v2.0.0-alpha.192`), `system.services` / `system.api.trace`, `encoding.base64`. Host test suites run with `toit tests/<name>_test.toit`.

**Contract (porta-owned, normative):** `~/workspaceToit/porta/docs/PANIC-REPORTING.md` (§1 wire shape, §3 Toit guidance) and `PROTOCOL.md` §6. Do not deviate from the wire shape. Full design: `docs/specs/2026-06-03-panic-capture-design.md`.

**Branch:** `feat/panic-capture` (already checked out; spec committed as `9efd68a`). Note: `src/supervisor.toit` has an unrelated uncommitted `GATEWAY-HOST` edit in the working tree — leave it; never `git add` it. Stage only the files each task names.

---

### Task 1: Drop-resistant `TelemetryBuffer.add`

At capacity, evict the oldest **non-`panic`** entry instead of the blind oldest. The backing `Deque` supports `operator []` and `remove --at` (verified against the SDK). All-`log` buffers behave exactly as before (oldest is the victim), so existing tests stay green.

**Files:**
- Modify: `src/telemetry_buffer.toit:19-24` (the `add` method)
- Test: `tests/telemetry_buffer_test.toit` (append new cases before the final `print`)

- [ ] **Step 1: Write the failing tests**

Insert these blocks into `tests/telemetry_buffer_test.toit` immediately before the final `print "telemetry buffer OK"` line:

```toit
  // Drop-resistant: a root-cause panic at the front survives a flood of logs.
  bp := TelemetryBuffer --cap=3
  bp.add {"kind": "panic", "text": "boom"}     // oldest entry, must be protected
  bp.add {"kind": "log", "text": "l1"}
  bp.add {"kind": "log", "text": "l2"}
  bp.add {"kind": "log", "text": "l3"}          // full → evict oldest NON-panic (l1)
  dp := bp.drain
  expect-equals 4 dp.size                        // marker + panic + l2 + l3
  expect (dp[0]["text"].contains "dropped 1")
  expect-equals "panic" dp[1]["kind"]            // panic survived at the front
  expect-equals "boom" dp[1]["text"]
  expect-equals "l2" dp[2]["text"]
  expect-equals "l3" dp[3]["text"]

  // All-panic at capacity: the incoming entry is dropped; the oldest panics stay.
  ap := TelemetryBuffer --cap=2
  ap.add {"kind": "panic", "text": "p1"}
  ap.add {"kind": "panic", "text": "p2"}
  ap.add {"kind": "panic", "text": "p3"}         // full of panics → drop incoming p3
  ap.add {"kind": "log", "text": "late"}         // also dropped (no non-panic to evict)
  da := ap.drain
  expect-equals 3 da.size                         // marker + p1 + p2
  expect (da[0]["text"].contains "dropped 2")
  expect-equals "p1" da[1]["text"]
  expect-equals "p2" da[2]["text"]
```

- [ ] **Step 2: Run the suite to verify the new cases fail**

Run: `toit tests/telemetry_buffer_test.toit`
Expected: FAIL — under the current blind-oldest policy the panic `"boom"` is evicted, so `expect-equals "panic" dp[1]["kind"]` (or the size assertion) fails.

- [ ] **Step 3: Implement drop-resistant eviction**

Replace the `add` method in `src/telemetry_buffer.toit` (currently lines 19-24):

```toit
  /** Appends $entry. At capacity, evicts the oldest non-"panic" entry so a panic
      survives buffer pressure; if every buffered entry is a panic, drops $entry. */
  add entry/Map -> none:
    if entries_.size >= cap_:
      victim := -1
      for i := 0; i < entries_.size; i++:
        if (entries_[i].get "kind") != "panic":
          victim = i
          break
      if victim >= 0:
        entries_.remove --at=victim
        dropped_++
      else:
        // Buffer is all panics: keep the oldest (root-cause) panics, drop $entry.
        dropped_++
        return
    entries_.add entry
```

- [ ] **Step 4: Run the full suite to verify it passes**

Run: `toit tests/telemetry_buffer_test.toit`
Expected: PASS, ending `telemetry buffer OK` (both the new cases and the pre-existing FIFO/cap cases).

- [ ] **Step 5: Commit**

```bash
git add src/telemetry_buffer.toit tests/telemetry_buffer_test.toit
git commit -m "feat(telemetry): drop-resistant buffer — protect panic entries

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

### Task 2: `TraceServiceProvider`

A provider for the system trace service that captures a trace into the shared buffer and returns the message so serial output is unchanged.

**Files:**
- Create: `src/trace_service.toit`
- Test: `tests/trace_service_test.toit`

- [ ] **Step 1: Write the failing test**

Create `tests/trace_service_test.toit`:

```toit
// tests/trace_service_test.toit
import expect show *
import encoding.base64
import nodus.telemetry_buffer show TelemetryBuffer
import nodus.trace_service show TraceServiceProvider

// A buffer whose add always throws, to prove the forwarding path never swallows
// a trace: handle-trace must still return the original message.
class ThrowingBuffer extends TelemetryBuffer:
  constructor: super --cap=8
  add entry/Map -> none: throw "BUFFER_FAIL"

main:
  buf := TelemetryBuffer --cap=8
  provider := TraceServiceProvider buf
  msg := #[0x01, 0x02, 0x03, 0xff]

  ret := provider.handle-trace msg
  expect-identical msg ret                       // returns the SAME bytes (serial intact)

  out := buf.drain
  expect-equals 1 out.size                        // exactly one panic entry buffered
  expect-equals "panic" out[0]["kind"]
  expect-equals (base64.encode msg) out[0]["text"]  // base64 of the raw bytes

  // Forwarding failure must not swallow the trace: still returns the message.
  tp := TraceServiceProvider ThrowingBuffer
  expect-identical msg (tp.handle-trace msg)

  print "trace service OK"
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `toit tests/trace_service_test.toit`
Expected: FAIL to compile — `nodus.trace_service` / `TraceServiceProvider` does not exist yet.

- [ ] **Step 3: Write the implementation**

Create `src/trace_service.toit`:

```toit
// src/trace_service.toit — forwards uncaught payload exceptions ("panics") as
// telemetry. Registered in the supervisor's remoting process; the Toit system
// routes every process's trace here. Per porta's PANIC-REPORTING.md: emit one
// {"kind":"panic","text":<base64 raw trace bytes>} entry and return the message
// so the system's built-in handler still prints the trace to serial.
import system.services
import system.api.trace show TraceService
import encoding.base64
import .telemetry_buffer show TelemetryBuffer

class TraceServiceProvider extends services.ServiceProvider
    implements services.ServiceHandler:
  buffer_/TelemetryBuffer
  constructor .buffer_:
    super "porta/trace" --major=0 --minor=2
    provides TraceService.SELECTOR --handler=this

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == TraceService.HANDLE-TRACE-INDEX: return handle-trace arguments
    unreachable

  /** Buffers the trace as a panic entry, then returns $message so the system
      still prints it to serial. Forwarding failures never swallow the trace. */
  handle-trace message/ByteArray -> ByteArray?:
    catch --trace:
      buffer_.add {"kind": "panic", "text": base64.encode message}
    return message
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `toit tests/trace_service_test.toit`
Expected: PASS, ending `trace service OK`.

- [ ] **Step 5: Commit**

```bash
git add src/trace_service.toit tests/trace_service_test.toit
git commit -m "feat(trace): TraceServiceProvider captures panics to telemetry

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

### Task 3: Wire the trace provider into the remoting process

Register `TraceServiceProvider` alongside the telemetry provider, sharing one `TelemetryBuffer`. This makes payload panics actually reach the buffer that `flush-telemetry_` ships.

**Files:**
- Modify: `src/supervisor.toit` — add an import (after line 18) and the wiring in `spawn-remoting_` (lines 302-306)

- [ ] **Step 1: Add the import**

In `src/supervisor.toit`, immediately after line 18 (`import .telemetry_service show ...`), add:

```toit
import .trace_service show TraceServiceProvider
```

- [ ] **Step 2: Hoist the shared buffer and install both providers**

In `spawn-remoting_`, replace this (lines 304-306):

```toit
    catch --trace:
      provider := TelemetryServiceProvider (TelemetryBuffer --cap=128)
      provider.install
```

with:

```toit
    catch --trace:
      buffer := TelemetryBuffer --cap=128
      (TelemetryServiceProvider buffer).install
      (TraceServiceProvider buffer).install
```

(The following lines in `spawn-remoting_` — the `ControlServiceProvider` setup and the `while true: sleep …` keep-alive — are unchanged.)

- [ ] **Step 3: Analyze the supervisor**

Run: `toit analyze src/supervisor.toit`
Expected: no errors and no warnings (clean analysis — the repo's standing bar for the supervisor).

- [ ] **Step 4: Re-run the affected host suites**

Run: `toit tests/telemetry_buffer_test.toit && toit tests/trace_service_test.toit && toit tests/telemetry_service_test.toit`
Expected: all PASS (`telemetry buffer OK`, `trace service OK`, `telemetry service OK`) — confirms the shared-buffer refactor didn't disturb the telemetry service.

- [ ] **Step 5: Commit**

```bash
git add src/supervisor.toit
git commit -m "feat(supervisor): register TraceServiceProvider in remoting process

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

> Note: `git add src/supervisor.toit` will also stage the pre-existing unrelated `GATEWAY-HOST` edit. Before committing, run `git diff --cached src/supervisor.toit` and confirm the only changes beyond the new import + wiring is that one address line; if you want to keep it out, `git add -p src/supervisor.toit` and stage only the import and `spawn-remoting_` hunks.

---

### Task 4: Document the new module

`CLAUDE.md` enumerates the service modules; add `trace_service` so the layout stays accurate.

**Files:**
- Modify: `CLAUDE.md` (the module-list sentence under "Layout")

- [ ] **Step 1: Edit the module list**

In `CLAUDE.md`, find the parenthesized module list that currently ends:

```
... control_service,
  telemetry_service, telemetry_buffer, telemetry_codec). Modules use internal relative
```

and change `telemetry_codec)` to `telemetry_codec, trace_service)`.

- [ ] **Step 2: Commit**

```bash
git add CLAUDE.md
git commit -m "docs(claude): list trace_service in the module layout

Co-Authored-By: Claude Opus 4.8 (1M context) <noreply@anthropic.com>"
```

---

## Done criteria

- `toit tests/telemetry_buffer_test.toit`, `toit tests/trace_service_test.toit`, and `toit tests/telemetry_service_test.toit` all pass.
- `toit analyze src/supervisor.toit` is clean.
- A payload panic, with `set-console` on, will land in the shared buffer and ship as a `{"kind":"panic","text":<b64>}` JSONL line on `data?id=` at the next `flush-telemetry_`, while still printing to serial.

## Deferred (not in this plan)

- **Hardware e2e** (spec §7): needs the porta retain/decode/CLI side too. Deploy a throwaway "panic-on-purpose" payload via `porta run`, `set-console on`, induce the panic, confirm the decoded trace in `porta monitor --follow` / `porta panic show`.
- **porta Go side**: separate repo/branch/plan.
