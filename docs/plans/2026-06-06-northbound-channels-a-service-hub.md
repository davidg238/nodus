# Northbound channels (a) — supervisor service hub + buffers — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Re-plumb the supervisor so it provides the SDK `PrintService` and `LogService` (capturing every container's `print`/`log.*`), keeps three separate in-RAM rings (print / log / metric), and migrates `schedule_store` to `Bucket --ram` — all behind the existing `console_forward` gate with **byte-compatible wire output** (no porta change).

**Architecture:** The supervisor's existing `spawn-remoting_` process becomes the hub: it installs `PrintCaptureProvider` + `LogCaptureProvider` (at `PRIORITY-PREFERRED-STRONGLY`, alongside the existing Telemetry/Trace/Control providers) and owns three bounded rings. Capture impls tee to UART via low-level `print_` (write-through + recursion break) and enqueue. The narrowed `TelemetryServiceProvider` is the cross-process **drain hub**: it holds all three rings and its `drain` returns a flat, wire-mapped list (`kind:"log"|"metric"|"panic"`) so `flush-telemetry_` is unchanged. Supervisor-originated diagnostics and panics move onto the standard `log` package / FATAL log entries.

**Tech Stack:** Toit (SDK `v2.0.0-alpha.192`), `system.services` (ServiceProvider/Client/Handler), `system.api.print` / `system.api.log`, `log` package, `system.storage` (`Bucket --ram`). Host test suites (`toit tests/<name>_test.toit`), host envelope for the multi-container integration test (`toit-envelope` skill).

---

## File structure

| File | Responsibility |
|------|----------------|
| `src/print_ring.toit` (new) | `PrintRing`: bounded ring of `{ts,text}`; evict-oldest; dropped-count marker on drain. |
| `src/log_ring.toit` (new) | `LogRing`: bounded ring of `{ts,level,message,tags}` + panic entries; level-aware eviction (protect ≥ERROR/FATAL); dropped-count marker. |
| `src/print_service.toit` (new) | Re-export `PrintServiceClient` + `PrintCaptureProvider` (provides SDK `PrintService` at PREFERRED-STRONGLY; tees to `print_`, enqueues to a `PrintRing`). |
| `src/log_service.toit` (new) | Re-export `LogServiceClient` + `LogCaptureProvider` (provides SDK `LogService` at PREFERRED-STRONGLY; tees to `print_`, enqueues to a `LogRing`). |
| `src/telemetry_buffer.toit` (modify) | Narrowed to the **metric ring**: entries `{ts,name,value}`, plain evict-oldest, dropped-count marker. Panic-protection removed. |
| `src/telemetry_service.toit` (modify) | Drop `log`/`LOG-INDEX`. `report` writes `{ts,name,value}`. Becomes the **drain hub**: holds print+log+metric rings; `drain` returns a flat wire-mapped list. |
| `src/telemetry_codec.toit` (modify) | Add pure `wire-entries --print --log --metric -> List` mapper (ring-native entries → kind-tagged wire entries). |
| `src/trace_service.toit` (modify) | Write panics to the **`LogRing`** as protected FATAL entries (`{ts,level:FATAL,message:<base64>,panic:true}`). |
| `src/schedule_store.toit` (modify) | Migrate off deprecated `esp32.rtc-user-bytes` → `Bucket --ram` (constructor takes a `storage.Bucket`). |
| `src/supervisor.toit` (modify) | `spawn-remoting_` builds 3 rings + installs the 2 capture providers + passes rings to Telemetry/Trace providers; `store` opens a RAM bucket; `log-watchdog-event_` routes through the `log` package. |
| `tests/print_ring_test.toit` (new) | `PrintRing` eviction + drain + marker. |
| `tests/log_ring_test.toit` (new) | `LogRing` level-aware eviction + panic protection + marker. |
| `tests/telemetry_codec_test.toit` (modify) | `wire-entries` mapping for all three streams + markers + panic. |
| `tests/telemetry_buffer_test.toit` (modify) | Narrowed metric-ring behavior. |
| `tests/telemetry_service_test.toit` (modify) | Hub: `report` + cross-process `drain` returns wire-mapped list. |
| `tests/schedule_store_test.toit` (new) | RAM-bucket round-trip + cold-boot (empty) + wake counting. |
| `examples/{chatty,wedge,control-demo,vindriktning}/*.toit` (modify) | Replace `tel.log "..."` with `log.<level> "..."` (keep `tel.report`). |
| `tests/print_capture_envelope_test.toit` (new) | Host-envelope: captor (real providers) + emitter container; asserts cross-container capture, precedence, structured level, `print_` bypass. |

### Locked entry shapes (used across tasks — keep consistent)

- **PrintRing** entry: `{"ts": int, "text": string}`. Drain dropped-marker (prepended when drops occurred): `{"ts": 0, "text": "print: dropped <N>", "dropped": <N>}`.
- **LogRing** entry: `{"ts": int, "level": int, "message": string, "tags": Map?}`. Panic entry: `{"ts": int, "level": 5, "message": <base64 str>, "panic": true}`. Drain dropped-marker: `{"ts": 0, "level": 3, "message": "log: dropped <N>", "dropped": <N>}`.
- **MetricRing** (`telemetry_buffer`) entry: `{"ts": int, "name": string, "value": any}`. Drain dropped-marker: `{"ts": 0, "dropped": <N>}`.
- **Levels** (`log.level`): TRACE 0, DEBUG 1, INFO 2, WARN 3, ERROR 4, FATAL 5. Protected-from-eviction = level ≥ `ERROR-LEVEL` (4).
- **Wire kinds** (unchanged from today): `{"kind":"log","text":...}`, `{"kind":"metric","name":...,"value":...}`, `{"kind":"panic","text":<base64>}`.

---

## Task 1: PrintRing

**Files:**
- Create: `src/print_ring.toit`
- Test: `tests/print_ring_test.toit`

- [ ] **Step 1: Write the failing test**

```toit
// tests/print_ring_test.toit
import expect show *
import nodus.print_ring show PrintRing

main:
  r := PrintRing --cap=3
  r.add {"ts": 1, "text": "a"}
  r.add {"ts": 2, "text": "b"}
  expect-equals 2 r.size

  out := r.drain
  expect-equals 2 out.size
  expect-equals "a" out[0]["text"]
  expect-equals 0 r.size
  expect-equals 0 (r.drain).size                 // empty drain → nothing

  // Overflow evicts the oldest and prepends a dropped marker on drain.
  4.repeat: | i | r.add {"ts": i, "text": "$i"}  // cap=3 → "0" evicted
  d := r.drain
  expect-equals 4 d.size                          // 1 marker + 3 survivors
  expect-equals 1 d[0]["dropped"]
  expect (d[0]["text"].contains "dropped 1")
  expect-equals "1" d[1]["text"]                  // oldest survivor

  // cap < 1 rejected.
  expect-throw "INVALID_ARGUMENT": PrintRing --cap=0
  print "print ring OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/print_ring_test.toit`
Expected: FAIL — `package 'nodus' does not contain 'print_ring'` / cannot find `PrintRing`.

- [ ] **Step 3: Write minimal implementation**

```toit
// src/print_ring.toit — a bounded in-RAM ring of raw print lines for one wake
// window. Lives in the spawned hub process; drained once per wake. RAM-only.
/**
A bounded ring of print entries (each a Map $(\{ts, text\})). At capacity, $add
  evicts the oldest entry and counts the drop; $drain returns every buffered entry
  oldest-first (after an optional dropped-count marker) and empties the ring.
*/
class PrintRing:
  cap_/int
  entries_/Deque := Deque
  dropped_/int := 0

  constructor --cap/int=64:
    if cap < 1: throw "INVALID_ARGUMENT"
    cap_ = cap

  /** Appends $entry $(\{ts, text\}); at capacity evicts the oldest entry. */
  add entry/Map -> none:
    if entries_.size >= cap_:
      entries_.remove-first
      dropped_++
    entries_.add entry

  /** Number of entries currently buffered (excludes the drain marker). */
  size -> int: return entries_.size

  /** Returns all entries oldest-first (after an optional dropped marker) and empties the ring. */
  drain -> List:
    out := []
    if dropped_ > 0:
      out.add {"ts": 0, "text": "print: dropped $dropped_", "dropped": dropped_}
      dropped_ = 0
    while not entries_.is-empty: out.add entries_.remove-first
    return out
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/print_ring_test.toit`
Expected: PASS — prints `print ring OK`.

- [ ] **Step 5: Commit**

```bash
git add src/print_ring.toit tests/print_ring_test.toit
git commit -m "feat(nodus): add PrintRing (bounded print stream ring)"
```

---

## Task 2: LogRing

**Files:**
- Create: `src/log_ring.toit`
- Test: `tests/log_ring_test.toit`

- [ ] **Step 1: Write the failing test**

```toit
// tests/log_ring_test.toit
import expect show *
import log.level show WARN-LEVEL ERROR-LEVEL FATAL-LEVEL INFO-LEVEL
import nodus.log_ring show LogRing

main:
  r := LogRing --cap=3
  r.add {"ts": 1, "level": INFO-LEVEL, "message": "a", "tags": null}
  r.add {"ts": 2, "level": WARN-LEVEL, "message": "b", "tags": {"k": "v"}}
  expect-equals 2 r.size
  out := r.drain
  expect-equals 2 out.size
  expect-equals "a" out[0]["message"]
  expect-equals "v" out[1]["tags"]["k"]
  expect-equals 0 r.size

  // Overflow (cap=3, 4 adds) evicts the oldest non-protected; prepends a WARN marker.
  4.repeat: | i | r.add {"ts": i, "level": INFO-LEVEL, "message": "$i", "tags": null}
  d := r.drain
  expect-equals 4 d.size                          // marker + 3 survivors
  expect-equals WARN-LEVEL d[0]["level"]
  expect-equals 1 d[0]["dropped"]                 // exactly one dropped
  expect-equals "1" d[1]["message"]               // oldest survivor

  // ERROR/FATAL are protected: an ERROR at the front survives a flood of INFO.
  p := LogRing --cap=3
  p.add {"ts": 1, "level": ERROR-LEVEL, "message": "boom", "tags": null}  // protected
  p.add {"ts": 2, "level": INFO-LEVEL, "message": "l1", "tags": null}
  p.add {"ts": 3, "level": INFO-LEVEL, "message": "l2", "tags": null}
  p.add {"ts": 4, "level": INFO-LEVEL, "message": "l3", "tags": null}     // evict oldest non-protected (l1)
  dp := p.drain
  expect-equals 4 dp.size                          // marker + boom + l2 + l3
  expect-equals 1 dp[0]["dropped"]
  expect-equals ERROR-LEVEL dp[1]["level"]
  expect-equals "boom" dp[1]["message"]
  expect-equals "l2" dp[2]["message"]

  // All-protected at capacity: incoming is dropped, protected entries stay.
  a := LogRing --cap=2
  a.add {"ts": 1, "level": FATAL-LEVEL, "message": "p1", "tags": null}
  a.add {"ts": 2, "level": ERROR-LEVEL, "message": "p2", "tags": null}
  a.add {"ts": 3, "level": INFO-LEVEL, "message": "late", "tags": null}   // no evictable → drop incoming
  da := a.drain
  expect-equals 3 da.size                          // marker + p1 + p2
  expect-equals 1 da[0]["dropped"]
  expect-equals "p1" da[1]["message"]
  expect-equals "p2" da[2]["message"]

  // Panic entries are FATAL and protected, drained verbatim.
  pa := LogRing --cap=2
  pa.add {"ts": 1, "level": FATAL-LEVEL, "message": "BASE64TRACE", "panic": true}
  pa.add {"ts": 2, "level": INFO-LEVEL, "message": "noise", "tags": null}
  pa.add {"ts": 3, "level": INFO-LEVEL, "message": "more", "tags": null}  // evict noise
  dpa := pa.drain
  expect-equals true dpa[1]["panic"]
  expect-equals "BASE64TRACE" dpa[1]["message"]

  expect-throw "INVALID_ARGUMENT": LogRing --cap=0
  print "log ring OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/log_ring_test.toit`
Expected: FAIL — cannot find `LogRing`.

- [ ] **Step 3: Write minimal implementation**

```toit
// src/log_ring.toit — a bounded in-RAM ring of leveled log records (and panics)
// for one wake window. Lives in the spawned hub process; drained once per wake.
import log.level show WARN-LEVEL ERROR-LEVEL

/**
A bounded ring of log entries (each a Map). At capacity, $add evicts the oldest
  entry whose level is below $ERROR-LEVEL so errors/fatals/panics survive buffer
  pressure; if every buffered entry is protected, the incoming entry is dropped.
  Drops are counted and surfaced as a leading WARN marker on $drain.
*/
class LogRing:
  cap_/int
  entries_/Deque := Deque
  dropped_/int := 0

  constructor --cap/int=64:
    if cap < 1: throw "INVALID_ARGUMENT"
    cap_ = cap

  /** Appends $entry $(\{ts, level, message, tags?\}) or a panic entry. At capacity,
      evicts the oldest entry with level < $ERROR-LEVEL; if none, drops $entry. */
  add entry/Map -> none:
    if entries_.size >= cap_:
      victim := -1
      for i := 0; i < entries_.size; i++:
        if entries_[i]["level"] < ERROR-LEVEL:
          victim = i
          break
      if victim >= 0:
        entries_.remove --at=victim
        dropped_++
      else:
        dropped_++
        return
    entries_.add entry

  /** Number of entries currently buffered (excludes the drain marker). */
  size -> int: return entries_.size

  /** Returns all entries oldest-first (after an optional WARN dropped marker) and empties the ring. */
  drain -> List:
    out := []
    if dropped_ > 0:
      out.add {"ts": 0, "level": WARN-LEVEL, "message": "log: dropped $dropped_", "dropped": dropped_}
      dropped_ = 0
    while not entries_.is-empty: out.add entries_.remove-first
    return out
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/log_ring_test.toit`
Expected: PASS — prints `log ring OK`.

- [ ] **Step 5: Commit**

```bash
git add src/log_ring.toit tests/log_ring_test.toit
git commit -m "feat(nodus): add LogRing (level-aware log/panic ring)"
```

---

## Task 3: `wire-entries` mapper

**Files:**
- Modify: `src/telemetry_codec.toit`
- Test: `tests/telemetry_codec_test.toit:1` (append new cases)

- [ ] **Step 1: Write the failing test**

Append to `tests/telemetry_codec_test.toit` `main` (after the existing assertions; add the import at top):

```toit
import log.level show INFO-LEVEL WARN-LEVEL FATAL-LEVEL
import nodus.telemetry_codec show build-data-body wire-entries
// ...existing test body...

  // wire-entries: each ring's native entries map to the legacy wire kinds.
  print-in := [{"ts": 5, "text": "hello"}, {"ts": 0, "text": "print: dropped 2", "dropped": 2}]
  log-in := [
    {"ts": 6, "level": INFO-LEVEL, "message": "info-line", "tags": null},
    {"ts": 7, "level": FATAL-LEVEL, "message": "BASE64", "panic": true},
    {"ts": 0, "level": WARN-LEVEL, "message": "log: dropped 1", "dropped": 1},
  ]
  metric-in := [{"ts": 8, "name": "pm25", "value": 13.0}, {"ts": 0, "dropped": 3}]

  w := wire-entries --print=print-in --log=log-in --metric=metric-in
  expect-equals 7 w.size
  // prints → kind:log text
  expect-equals "log" w[0]["kind"]
  expect-equals "hello" w[0]["text"]
  expect-equals "log" w[1]["kind"]
  expect (w[1]["text"].contains "dropped 2")
  // log INFO → level-prefixed; panic → kind:panic verbatim; dropped → kind:log
  expect-equals "log" w[2]["kind"]
  expect-equals "INFO: info-line" w[2]["text"]
  expect-equals "panic" w[3]["kind"]
  expect-equals "BASE64" w[3]["text"]
  expect-equals "log" w[4]["kind"]
  expect (w[4]["text"].contains "dropped 1")
  // metric → kind:metric (value preserved); metric dropped → kind:log
  expect-equals "metric" w[5]["kind"]
  expect-equals "pm25" w[5]["name"]
  expect-equals 13.0 w[5]["value"]
  expect-equals "log" w[6]["kind"]
  expect (w[6]["text"].contains "dropped 3")
  print "telemetry codec OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/telemetry_codec_test.toit`
Expected: FAIL — cannot find `wire-entries`.

- [ ] **Step 3: Write minimal implementation**

Append to `src/telemetry_codec.toit` (add the import at top):

```toit
import log.level show level-name

/**
Maps the three rings' native drained entries to the legacy porta wire shapes,
  preserving byte-compatibility for sub-spec (a): prints + leveled logs both
  become $(\{"kind":"log","text":...\}) (log level folded into the text), panics
  become $(\{"kind":"panic","text":<base64>\}), and metrics become
  $(\{"kind":"metric","name":...,"value":...\}). Dropped-count markers from any
  ring surface as $(\{"kind":"log"\}) lines.
*/
wire-entries --print/List --log/List --metric/List -> List:
  out := []
  print.do: | e/Map | out.add {"kind": "log", "text": e["text"]}
  log.do: | e/Map |
    if e.get "panic": out.add {"kind": "panic", "text": e["message"]}
    else if e.get "dropped": out.add {"kind": "log", "text": e["message"]}
    else: out.add {"kind": "log", "text": "$(level-name e["level"]): $e["message"]"}
  metric.do: | e/Map |
    if e.get "dropped": out.add {"kind": "log", "text": "telemetry: dropped $e["dropped"]"}
    else: out.add {"kind": "metric", "name": e["name"], "value": e["value"]}
  return out
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/telemetry_codec_test.toit`
Expected: PASS — prints `telemetry codec OK`.

- [ ] **Step 5: Commit**

```bash
git add src/telemetry_codec.toit tests/telemetry_codec_test.toit
git commit -m "feat(nodus): wire-entries mapper (rings -> legacy wire kinds)"
```

---

## Task 4: PrintCaptureProvider

**Files:**
- Create: `src/print_service.toit`

(No standalone host unit test — provider behavior is covered by the host-envelope test in Task 9. This task is a pure additive compile-clean unit.)

- [ ] **Step 1: Write the implementation**

```toit
// src/print_service.toit — the supervisor-side capture of the SDK PrintService.
// Installing this at PRIORITY-PREFERRED-STRONGLY makes every container's vanilla
// `print` funnel here; the impl tees to UART via the low-level `print_` (which is
// NOT routed through PrintService, so it is both the write-through tee and the
// recursion break) and enqueues into a PrintRing.
import system.services
import system.api.print show PrintService PrintServiceClient
import .print_ring show PrintRing

export PrintServiceClient

class PrintCaptureProvider extends services.ServiceProvider
    implements PrintService services.ServiceHandler:
  ring_/PrintRing
  constructor .ring_:
    super "porta/print-capture" --major=1 --minor=0
    provides PrintService.SELECTOR --handler=this
        --priority=services.ServiceProvider.PRIORITY-PREFERRED-STRONGLY

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == PrintService.PRINT-INDEX: return print arguments
    unreachable

  /** Tees $message to UART via the low-level print_ (no re-entry) and buffers it. */
  print message/string -> none:
    print_ message
    ring_.add {"ts": Time.now.ns-since-epoch, "text": message}
```

- [ ] **Step 2: Verify it analyzes clean**

Run: `toit analyze src/print_service.toit` *(or rely on the next task's test run)*
Expected: no errors (only any pre-existing repo-wide deprecation notes).

- [ ] **Step 3: Commit**

```bash
git add src/print_service.toit
git commit -m "feat(nodus): PrintCaptureProvider (capture container print -> PrintRing)"
```

---

## Task 5: LogCaptureProvider

**Files:**
- Create: `src/log_service.toit`

- [ ] **Step 1: Write the implementation**

```toit
// src/log_service.toit — the supervisor-side capture of the SDK LogService.
// Installing this at PRIORITY-PREFERRED-STRONGLY makes every container's `log.*`
// funnel here WITH its level/tags preserved (provide Log as well as Print, else
// log records degrade through StandardLogService_ -> print and lose structure).
// Tees to UART via the low-level print_ (no re-entry) and enqueues to a LogRing.
import system.services
import system.api.log show LogService LogServiceClient
import log.level show level-name
import .log_ring show LogRing

export LogServiceClient

class LogCaptureProvider extends services.ServiceProvider
    implements LogService services.ServiceHandler:
  ring_/LogRing
  constructor .ring_:
    super "porta/log-capture" --major=1 --minor=0
    provides LogService.SELECTOR --handler=this
        --priority=services.ServiceProvider.PRIORITY-PREFERRED-STRONGLY

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == LogService.LOG-INDEX:
      return log arguments[0] arguments[1] arguments[2] arguments[3] arguments[4]
    unreachable

  /** Tees a formatted line to UART via print_ (no re-entry) and buffers the
      structured record (level + tags preserved). */
  log level/int message/string names/List? keys/List? values/List? -> none:
    print_ "$(level-name level): $message"
    tags/Map? := null
    if keys and values and keys.size == values.size and keys.size > 0:
      tags = {:}
      keys.size.repeat: | i | tags[keys[i]] = values[i]
    ring_.add {"ts": Time.now.ns-since-epoch, "level": level, "message": message, "tags": tags}
```

- [ ] **Step 2: Verify it analyzes clean**

Run: `toit analyze src/log_service.toit`
Expected: no errors.

- [ ] **Step 3: Commit**

```bash
git add src/log_service.toit
git commit -m "feat(nodus): LogCaptureProvider (capture container log.* -> LogRing)"
```

---

## Task 6: schedule_store → `Bucket --ram`

**Files:**
- Modify: `src/schedule_store.toit`
- Modify: `src/supervisor.toit:107` (open the RAM bucket; remove the bare `ScheduleStore` construction)
- Test: `tests/schedule_store_test.toit`

- [ ] **Step 1: Write the failing test**

```toit
// tests/schedule_store_test.toit
import expect show *
import system.storage
import nodus.schedule_store show ScheduleStore

main:
  // Fresh (cold-boot equivalent): empty bucket → last-poll 0, wakes counts this construction.
  bucket := storage.Bucket.open --ram "porta/schedule-test"
  bucket.remove "last-poll-us"   // ensure a clean slate for a repeatable run
  bucket.remove "wakes"

  s1 := ScheduleStore bucket
  expect-equals 0 s1.last-poll-us
  expect-equals 1 s1.wakes

  // Round-trip last-poll-us.
  s1.last-poll-us = 123_456
  expect-equals 123_456 s1.last-poll-us

  // A new construction over the SAME (surviving) bucket counts another wake and
  // reads back the persisted last-poll-us (the deep-sleep-survives semantics).
  s2 := ScheduleStore bucket
  expect-equals 2 s2.wakes
  expect-equals 123_456 s2.last-poll-us

  bucket.remove "last-poll-us"
  bucket.remove "wakes"
  print "schedule store OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/schedule_store_test.toit`
Expected: FAIL — `ScheduleStore` constructor takes no positional argument (current signature is argument-less).

- [ ] **Step 3: Write minimal implementation**

Replace `src/schedule_store.toit` entirely:

```toit
// device/schedule_store.toit
import system.storage

/**
Wall-clock microseconds that advance across deep-sleep. Time.monotonic-us
  (default --since-wakeup=false) already accumulates time spent in deep sleep,
  so it is a monotonic clock across sleep cycles without any additional offset.
*/
clock-us -> int:
  return Time.monotonic-us

/**
Scheduler state backed by a RAM $storage.Bucket. RAM buckets survive deep-sleep
  but NOT a cold power-cycle, so an empty bucket (no $LAST-POLL-KEY) is a cold
  boot: last-poll reads 0, forcing the first wake to poll. $wakes is incremented
  on each construction. Replaces the deprecated esp32.rtc-user-bytes backing.
*/
class ScheduleStore:
  static LAST-POLL-KEY ::= "last-poll-us"
  static WAKES-KEY ::= "wakes"
  bucket_/storage.Bucket

  constructor .bucket_:
    next-wakes := (bucket_.get WAKES-KEY --if-absent=: 0) + 1
    bucket_[WAKES-KEY] = next-wakes

  last-poll-us -> int:
    return bucket_.get LAST-POLL-KEY --if-absent=: 0

  last-poll-us= value/int -> none:
    bucket_[LAST-POLL-KEY] = value

  /** Returns the cumulative wake count since the last cold boot (including this wake). */
  wakes -> int:
    return bucket_.get WAKES-KEY --if-absent=: 0
```

Update `src/supervisor.toit:107` — replace:

```toit
  store := ScheduleStore
```

with:

```toit
  store := ScheduleStore (storage.Bucket.open --ram "porta/schedule")
```

(`system.storage` is already imported in supervisor.toit.)

- [ ] **Step 4: Run test + suites + analyze**

Run: `toit tests/schedule_store_test.toit`
Expected: PASS — prints `schedule store OK`.

Run: `toit analyze src/supervisor.toit`
Expected: no new errors (supervisor still compiles; only the store construction changed).

- [ ] **Step 5: Commit**

```bash
git add src/schedule_store.toit tests/schedule_store_test.toit src/supervisor.toit
git commit -m "refactor(nodus): back ScheduleStore with Bucket --ram (retire rtc-user-bytes)"
```

---

## Task 7: Narrow metric ring + telemetry_service hub + trace→LogRing + rewire `spawn-remoting_`

This is the integration task. It lands the producer/buffer split as one coherent, compile-clean, analyze-clean commit. Do the steps in order; the final run gates the commit.

**Files:**
- Modify: `src/telemetry_buffer.toit` (narrow to metric ring)
- Modify: `src/telemetry_service.toit` (drop log; hub drain)
- Modify: `src/trace_service.toit` (panics → LogRing)
- Modify: `src/supervisor.toit:451-463` (`spawn-remoting_` builds rings + installs 5 providers)
- Test: `tests/telemetry_buffer_test.toit` (rewrite), `tests/telemetry_service_test.toit` (rewrite)

- [ ] **Step 1: Write the failing tests**

Replace `tests/telemetry_buffer_test.toit` entirely (metric ring is now pure `{ts,name,value}`, plain evict-oldest):

```toit
// device/telemetry_buffer_test.toit — the metric ring.
import expect show *
import nodus.telemetry_buffer show TelemetryBuffer

main:
  buf := TelemetryBuffer --cap=3
  buf.add {"ts": 1, "name": "pm", "value": 13.0}
  buf.add {"ts": 2, "name": "n", "value": 7}
  expect-equals 2 buf.size

  out := buf.drain
  expect-equals 2 out.size
  expect-equals "pm" out[0]["name"]
  expect-equals 13.0 out[0]["value"]
  expect (out[0]["value"] is float)
  expect-equals 7 out[1]["value"]
  expect (out[1]["value"] is int)
  expect-equals 0 buf.size
  expect-equals 0 (buf.drain).size

  // Overflow evicts oldest, prepends a dropped marker on drain.
  4.repeat: | i | buf.add {"ts": i, "name": "c", "value": i}   // cap=3 → first dropped
  d := buf.drain
  expect-equals 4 d.size                          // marker + 3 survivors
  expect-equals 1 d[0]["dropped"]
  expect-equals 1 d[1]["value"]                   // oldest survivor (i=1)

  expect-throw "INVALID_ARGUMENT": TelemetryBuffer --cap=0
  print "telemetry buffer OK"
```

Replace `tests/telemetry_service_test.toit` entirely (hub: `report` → metric, `drain` → wire-mapped list across all three rings):

```toit
// device/telemetry_service_test.toit — the drain hub.
import expect show *
import nodus.telemetry_buffer show TelemetryBuffer
import nodus.print_ring show PrintRing
import nodus.log_ring show LogRing
import nodus.telemetry_service show TelemetryServiceClient TelemetryServiceProvider

main:
  metric := TelemetryBuffer --cap=64
  prints := PrintRing --cap=64
  logs := LogRing --cap=64
  spawn::
    provider := TelemetryServiceProvider --metric=metric --prints=prints --logs=logs
    provider.install
    sleep (Duration --s=2)
    provider.uninstall
  sleep --ms=200  // let the provider register before opening a client

  // A direct ring write simulates captured print/log alongside RPC-reported metrics.
  prints.add {"ts": 1, "text": "captured-print"}
  logs.add {"ts": 2, "level": 4, "message": "captured-error", "tags": null}

  client := TelemetryServiceClient
  client.open
  client.report "pm" 13.0          // float metric over RPC
  client.report "n" 7              // int metric over RPC
  out := client.drain
  // Order: prints, then logs, then metrics (per wire-entries).
  expect-equals 4 out.size
  expect-equals "log" out[0]["kind"]
  expect-equals "captured-print" out[0]["text"]
  expect-equals "log" out[1]["kind"]
  expect-equals "ERROR: captured-error" out[1]["text"]
  expect-equals "metric" out[2]["kind"]
  expect-equals 13.0 out[2]["value"]
  expect (out[2]["value"] is float)
  expect-equals 7 out[3]["value"]
  expect (out[3]["value"] is int)
  // Drain emptied every ring.
  expect-equals 0 (client.drain).size
  client.close
  print "telemetry service OK"
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `toit tests/telemetry_buffer_test.toit` then `toit tests/telemetry_service_test.toit`
Expected: FAIL — buffer entries lack `name`/`value` in new shape paths; `TelemetryServiceProvider` has no `--metric/--prints/--logs` constructor; `drain` returns the old shape.

- [ ] **Step 3: Narrow the metric ring (`src/telemetry_buffer.toit`)**

Replace the file body with the pure metric ring (drop panic-protection; entries are `{ts,name,value}`; marker `{ts:0,dropped:N}`):

```toit
// device/telemetry_buffer.toit — the metric ring: a bounded in-RAM ring of
// {ts,name,value} metric entries for one wake window. Lives in the spawned hub
// process; drained once per wake before deep-sleep. RAM-only by design.
/**
A bounded ring of metric entries (each a Map $(\{ts, name, value\})). At capacity,
  $add evicts the oldest entry and counts the drop; $drain returns every buffered
  entry oldest-first (after an optional dropped-count marker) and empties the ring.
*/
class TelemetryBuffer:
  cap_/int
  entries_/Deque := Deque
  dropped_/int := 0

  constructor --cap/int=128:
    if cap < 1: throw "INVALID_ARGUMENT"
    cap_ = cap

  /** Appends metric $entry $(\{ts, name, value\}); at capacity evicts the oldest entry. */
  add entry/Map -> none:
    if entries_.size >= cap_:
      entries_.remove-first
      dropped_++
    entries_.add entry

  /** Number of entries currently buffered (excludes the drain marker). */
  size -> int: return entries_.size

  /** Returns all entries oldest-first (after an optional dropped marker) and empties the ring. */
  drain -> List:
    out := []
    if dropped_ > 0:
      out.add {"ts": 0, "dropped": dropped_}
      dropped_ = 0
    while not entries_.is-empty: out.add entries_.remove-first
    return out
```

- [ ] **Step 4: Rewrite the service hub (`src/telemetry_service.toit`)**

```toit
// device/telemetry_service.toit — the device-wide telemetry API + the drain hub.
// Payload apps open a TelemetryServiceClient and call `report` for metrics; the
// provider (spawned by the supervisor) buffers them in the metric ring. The same
// provider owns the print + log rings (fed by the Print/Log capture providers)
// and `drain` returns a single flat, wire-mapped list of all three streams.
import system.services
import .telemetry_buffer show TelemetryBuffer
import .print_ring show PrintRing
import .log_ring show LogRing
import .telemetry_codec show wire-entries

interface TelemetryService:
  static SELECTOR ::= services.ServiceSelector
      --uuid="7c3a1e90-2b4d-4f8a-9c6e-5a1b2c3d4e5f"
      --major=1
      --minor=0

  /** Reports a scalar metric $value under $name. $value must be an int, float, bool, or string. */
  report name/string value -> none
  static REPORT-INDEX ::= 1

  /** Returns a flat, wire-mapped list of all buffered print/log/metric entries and empties the rings. */
  drain -> List
  static DRAIN-INDEX ::= 2

class TelemetryServiceClient extends services.ServiceClient implements TelemetryService:
  static SELECTOR ::= TelemetryService.SELECTOR
  constructor selector/services.ServiceSelector=SELECTOR:
    assert: selector.matches SELECTOR
    super selector

  report name/string value -> none: invoke_ TelemetryService.REPORT-INDEX [name, value]
  drain -> List: return invoke_ TelemetryService.DRAIN-INDEX null

class TelemetryServiceProvider extends services.ServiceProvider
    implements TelemetryService services.ServiceHandler:
  metric_/TelemetryBuffer
  prints_/PrintRing
  logs_/LogRing
  constructor --metric/TelemetryBuffer --prints/PrintRing --logs/LogRing:
    metric_ = metric
    prints_ = prints
    logs_ = logs
    super "porta/telemetry" --major=1 --minor=0
    provides TelemetryService.SELECTOR --handler=this

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == TelemetryService.REPORT-INDEX:
      return report arguments[0] arguments[1]
    if index == TelemetryService.DRAIN-INDEX: return drain
    unreachable

  report name/string value -> none:
    metric_.add {"ts": Time.now.ns-since-epoch, "name": name, "value": value}

  drain -> List:
    return wire-entries --print=prints_.drain --log=logs_.drain --metric=metric_.drain
```

Note the **removed** `LOG-INDEX`/`log` — see Task 8 for the supervisor + example callers. `report`'s `REPORT-INDEX` value (1) is unchanged for wire stability with any in-flight clients; `DRAIN-INDEX` stays 2.

- [ ] **Step 5: Redirect panics to the LogRing (`src/trace_service.toit`)**

```toit
// src/trace_service.toit — forwards uncaught payload exceptions ("panics") as
// protected FATAL log records. Registered in the supervisor's remoting process;
// the Toit system routes every process's trace here. Per porta's
// PANIC-REPORTING.md the drain emits {"kind":"panic","text":<base64 raw trace>}
// (see telemetry_codec.wire-entries) and handle-trace returns the message so the
// system's built-in handler still prints the trace to serial.
import system.services
import system.api.trace show TraceService
import encoding.base64
import log.level show FATAL-LEVEL
import .log_ring show LogRing

class TraceServiceProvider extends services.ServiceProvider
    implements TraceService services.ServiceHandler:
  logs_/LogRing
  constructor .logs_:
    super "porta/trace" --major=0 --minor=2
    provides TraceService.SELECTOR --handler=this

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == TraceService.HANDLE-TRACE-INDEX: return handle-trace arguments
    unreachable

  /** Buffers the trace as a protected FATAL panic entry, then returns $message
      (never null) so the system still prints it to serial. Forwarding failures
      are traced but never propagate. */
  handle-trace message/ByteArray -> ByteArray?:
    catch --trace:
      logs_.add {"ts": Time.now.ns-since-epoch, "level": FATAL-LEVEL, "message": base64.encode message, "panic": true}
    return message
```

- [ ] **Step 6: Rewire `spawn-remoting_` (`src/supervisor.toit:451-463`)**

Replace the body of `spawn-remoting_`:

```toit
/** Spawns the hub in its own process: the three rings, the Print/Log capture
    providers, plus the Telemetry (drain hub), Trace, and Control providers. */
spawn-remoting_ -> none:
  spawn::
    catch --trace:
      metric := TelemetryBuffer --cap=128
      prints := PrintRing --cap=64
      logs := LogRing --cap=64
      (PrintCaptureProvider prints).install
      (LogCaptureProvider logs).install
      (TelemetryServiceProvider --metric=metric --prints=prints --logs=logs).install
      (TraceServiceProvider logs).install
      // ControlService reads the NVS config blob live (its own bucket handle in
      // this spawned process), so a `set` drained later this wake is visible.
      config-bucket := storage.Bucket.open --flash BUCKET-NAME
      control := ControlServiceProvider:: load-config config-bucket
      control.install
      print "supervisor: print + log + telemetry + trace + control providers registered"
      while true: sleep (Duration --s=3600)  // outlive the wake window; deep-sleep ends it
```

Add imports near the other `import .telemetry_*` lines in `src/supervisor.toit`:

```toit
import .print_ring show PrintRing
import .log_ring show LogRing
import .print_service show PrintCaptureProvider
import .log_service show LogCaptureProvider
```

> `flush-telemetry_` is **unchanged**: `TelemetryServiceClient.drain` already returns the flat wire-mapped list, and `build-data-body` already JSONL-encodes it.

- [ ] **Step 7: Run the unit suites + analyze**

Run:
```bash
toit tests/telemetry_buffer_test.toit
toit tests/telemetry_service_test.toit
toit analyze src/supervisor.toit
```
Expected: both tests PASS; supervisor analyzes clean (only any pre-existing `schedule_store`/repo-wide deprecation notes — note: the `esp32.rtc-user-bytes` deprecation that previously appeared is now GONE since Task 6 removed it).

> If `toit analyze src/supervisor.toit` flags `log-watchdog-event_` calling the removed `TelemetryServiceClient.log`, that is expected and is fixed in Task 8. To keep this commit green, perform **Task 8 Step 3** (the `log-watchdog-event_` rewrite) as part of this commit. (The example callers in `examples/` are separate sub-packages and do not break supervisor analysis.)

- [ ] **Step 8: Commit**

```bash
git add src/telemetry_buffer.toit src/telemetry_service.toit src/trace_service.toit src/supervisor.toit \
        tests/telemetry_buffer_test.toit tests/telemetry_service_test.toit
git commit -m "feat(nodus): split northbound producers into print/log/metric rings + drain hub"
```

---

## Task 8: Supervisor diagnostics via `log` + example migration

**Files:**
- Modify: `src/supervisor.toit` (`log-watchdog-event_`)
- Modify: `examples/chatty/chatty.toit`, `examples/wedge/wedge.toit`, `examples/control-demo/control_demo.toit`, `examples/vindriktning/vin.toit`

> If Task 7 Step 7 required folding the `log-watchdog-event_` rewrite into the Task 7 commit (to keep supervisor analysis green), do only the **example migration** here and adjust the commit message.

- [ ] **Step 1: Inspect the current `log-watchdog-event_`**

Run: `toit analyze src/supervisor.toit` (confirms whether it still references the removed `.log`).
Expected: an error at `tclient.log text` if not yet rewritten.

- [ ] **Step 2: Rewrite `log-watchdog-event_` (`src/supervisor.toit:465-487`)**

Replace the helper with a thin wrapper over the `log` package (captured by the hub's `LogCaptureProvider` like any other container's logs). Add `import log` to the supervisor imports.

```toit
/**
Records a supervisor-originated watchdog lifecycle line at the given $level via
  the standard `log` package, which the hub's LogCaptureProvider captures into the
  LogRing (and tees to serial). Delivery northbound is best-effort under the
  forwarding gate, like all telemetry; the once-only "abandoned" event is not a
  delivery guarantee — durable health-event delivery is a follow-up (issue #3).
*/
log-watchdog-event_ text/string --level/int=log.WARN-LEVEL -> none:
  log.log level text
```

Update the three call sites to pass the right level (`src/supervisor.toit:431,:435,:440`):

```toit
      log-watchdog-event_ "watchdog: $name missed checkin — restart $(wd.restart-count name)/$(wd.max-restarts) (gid=$fresh.gid)"   // WARN (default)
```
```toit
      log-watchdog-event_ --level=log.ERROR-LEVEL "watchdog: $name missed checkin — restart failed (image missing or won't start)"
```
```toit
      log-watchdog-event_ --level=log.ERROR-LEVEL "watchdog: $name abandoned after $(wd.max-restarts) restarts — no longer restarting"
```

> `log.WARN-LEVEL` / `log.ERROR-LEVEL` are exported by the `log` package (`export *`).

- [ ] **Step 3: Migrate the examples off `TelemetryServiceClient.log`**

`examples/chatty/chatty.toit` — add `import log`; replace line 13:

```toit
    log.info "chatty: tick $i"
```

`examples/wedge/wedge.toit` — add `import log`; replace lines 24, 31:

```toit
  log.info "wedge: boot — registering watchdog (deadline $(CHECKIN-DEADLINE-MS)ms), then going silent"
```
```toit
  log.info "wedge: registered — now wedged (never checking in); expecting a watchdog restart"
```

`examples/control-demo/control_demo.toit` — add `import log`; replace line 17 (keep the `tel.report` on line 18):

```toit
  log.info "control-demo: target=$target"
```

`examples/vindriktning/vin.toit` — add `import log`; replace line 53 (keep the `tel.report "pm25" pm25` on line 54):

```toit
      log.info "vin: pm25=$pm25 (olympic of $(snapshot.size))"
```

> Each example keeps its `TelemetryServiceClient` for `report`; only the `.log` calls move. `import nodus.telemetry_service show TelemetryServiceClient` stays.

- [ ] **Step 4: Verify everything builds**

Run the full host suite + supervisor analysis + an example compile:
```bash
for t in tests/*_test.toit; do toit "$t" || echo "FAIL: $t"; done
toit analyze src/supervisor.toit
toit compile -s -o /tmp/vin.snapshot examples/vindriktning/vin.toit
toit compile -s -o /tmp/chatty.snapshot examples/chatty/chatty.toit
```
Expected: every suite prints its `... OK` line; supervisor analyzes clean; example snapshots compile.

- [ ] **Step 5: Commit**

```bash
git add src/supervisor.toit examples/chatty/chatty.toit examples/wedge/wedge.toit \
        examples/control-demo/control_demo.toit examples/vindriktning/vin.toit
git commit -m "refactor(nodus): route supervisor + example diagnostics through the log package"
```

---

## Task 9: Host-envelope capture integration test

Promote the 2026-06-06 gating spike to a checked-in test: a captor container running the real `PrintCaptureProvider` + `LogCaptureProvider`, plus an emitter container, asserting cross-container capture, priority precedence over the system default, structured-level preservation, and `print_` bypass.

**Files:**
- Create: `tests/print_capture_envelope_test.toit`

- [ ] **Step 1: Refer to the envelope skill**

Invoke the `toit-envelope` skill for the exact host-envelope harness commands (build/run a host firmware with two containers). Mirror the prior spike at `/tmp/spike` (recorded in the northbound-channels memory): two containers `captor` (installs both capture providers at PREFERRED-STRONGLY, then drains and prints the captured entries with recognizable markers) and `emitter` (after a short delay, does `print "EMIT-hello"`, `log.warn "EMIT-warn"`, and one `print_ "EMIT-bypass"`).

- [ ] **Step 2: Write the integration test (single-process host approximation)**

A full two-container envelope requires the envelope harness; a host-process approximation (same SDK service resolution) covers capture + structured level + drain shape without the envelope build. Write this host test first (fast feedback), then add the envelope variant if device/multi-container parity is wanted:

```toit
// tests/print_capture_envelope_test.toit
import expect show *
import log
import log.level show WARN-LEVEL
import nodus.print_ring show PrintRing
import nodus.log_ring show LogRing
import nodus.print_service show PrintCaptureProvider
import nodus.log_service show LogCaptureProvider

main:
  prints := PrintRing --cap=16
  logs := LogRing --cap=16
  spawn::
    (PrintCaptureProvider prints).install
    (LogCaptureProvider logs).install
    sleep (Duration --s=2)
  sleep --ms=200  // providers register before this process resolves its print/log clients

  // A vanilla print and a leveled log from THIS process funnel to the providers.
  print "EMIT-hello"
  log.warn "EMIT-warn" --tags={"k": "v"}
  sleep --ms=50  // let the RPCs land

  pe := prints.drain
  le := logs.drain
  expect (pe.any: it["text"] == "EMIT-hello")
  warn := le.first: it.get "message" == "EMIT-warn"
  expect-equals WARN-LEVEL warn["level"]          // structured level preserved (not degraded to print)
  expect-equals "v" warn["tags"]["k"]
  print_ "print capture envelope OK"               // print_ so this line is NOT recaptured
```

> Note: the providers capture this process's own `print`/`log` once installed; the final status uses `print_` deliberately so it bypasses capture (the recursion-break / tee behavior). If `print "...OK"` were used it would be captured, not shown — `print_` is the correct status channel here.

- [ ] **Step 3: Run the test**

Run: `toit tests/print_capture_envelope_test.toit`
Expected: PASS — prints `print capture envelope OK` (via `print_`).

- [ ] **Step 4: Commit**

```bash
git add tests/print_capture_envelope_test.toit
git commit -m "test(nodus): host capture integration (print/log providers + structured level)"
```

---

## Final verification (before handing off to sub-spec b)

- [ ] **All host suites green:**

```bash
for t in tests/*_test.toit; do echo "== $t =="; toit "$t" || echo "FAIL: $t"; done
```
Expected: every suite prints its `... OK`; no `FAIL:` lines. (Suite count grows by 4: `print_ring_test`, `log_ring_test`, `schedule_store_test`, `print_capture_envelope_test`.)

- [ ] **Supervisor analyzes clean:**

```bash
toit analyze src/supervisor.toit
```
Expected: no errors; no `esp32.rtc-user-bytes` deprecation (retired in Task 6).

- [ ] **No stale `TelemetryService.log` / `LOG-INDEX` references remain:**

```bash
grep -rn "LOG-INDEX\|\.log \"" src/ examples/ | grep -v "log_ring\|log_service\|log\.\(info\|warn\|error\|debug\|fatal\|trace\|log\)"
```
Expected: no hits referencing the removed telemetry `log` method.

- [ ] **Wire shape is unchanged** (manual review against `flush-telemetry_` / `build-data-body`): drained entries are still `{"kind":"log"|"metric"|"panic", ...}` JSONL. Confirm by reading `wire-entries` output shapes in the Task 3 test.

- [ ] **Device parity (optional, only if wanted):** reflash fwkb and confirm the Print/Log providers supersede the ESP32 system default (SDK-level resolution is identical to host; considered low-risk per spec §6/§7). fwkb is on prod `.176` (hello/oom/wedge) — do **not** reflash unprompted.

---

## Notes for the implementer

- **Wire byte-compat caveat (acceptable, per spec §4.2 / R2):** stream interleaving is not preserved — `drain` emits all prints, then all logs, then all metrics. porta timestamps lines on receipt, so cross-stream order is not semantically load-bearing in (a); per-entry `ts` is captured in the rings now and ships in sub-spec (b). Supervisor diagnostics gain a `LEVEL:` text prefix (e.g. `WARN: watchdog: ...`) — intended ("log level folded into the text for now").
- **Why `report`'s index stays 1:** keeping `REPORT-INDEX`/`DRAIN-INDEX` stable avoids breaking any in-flight client during a rolling supervisor update; only `LOG-INDEX` (0) is retired.
- **`Bucket --ram` on host:** the host storage service provides RAM buckets process-locally; the `schedule_store_test` clears its keys for repeatable runs. On device, the RAM bucket survives deep-sleep and is wiped on power-loss — matching the old magic-number cold-boot semantics.
- **Do not touch the `console_forward` gate** in this sub-spec — it stays as the on/off for `flush-telemetry_`. Replacing it with the `set-forward` verb is sub-spec (b).
```
