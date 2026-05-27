# Always-on vin Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make vin an always-on (`run-loop`) payload on a supervisor that never deep-sleeps, with a HW-watchdog backstop and a cross-container WatchdogService that auto-restarts a wedged payload.

**Architecture:** The supervisor's `main` branches on a persisted power mode (NVS, default `deep-sleep` = today's path, unchanged). In `always-on` mode it brings the link up once, starts payloads, installs a `WatchdogService` provider **in the main process** (so it holds the `Container` handles needed to restart), then runs one supervised loop: feed HW watchdog → ensure link → poll/drain/reconcile → sweep watchdog deadlines (restart wedged payloads) → flush/report → sleep to next window. vin becomes a daemon: a reader task fills a bounded window from the PM1006; a report task every ~60s ships the olympic mean and checks in to the watchdog (gated on a frame having arrived, so the heartbeat can't lie).

**Tech Stack:** Toit (SDK pin v2.0.0-alpha.192), `system.services` RPC, `system.containers`, `esp32` HW watchdog, `system.storage` NVS. Host suites run with `toit tests/<name>_test.toit`.

**Spec:** `docs/specs/2026-05-27-always-on-vin-design.md` (Decision log §1–7).

---

## File Structure

**Create:**
- `src/watchdog_registry.toit` — pure liveness-tracking logic (name→entry: gid, deadline, last-checkin, restart-count), no device deps. Host-testable. One responsibility: decide which managed payloads are overdue.
- `src/watchdog_service.toit` — `WatchdogService` interface + `WatchdogServiceClient` + `WatchdogServiceProvider`. The provider wraps a `WatchdogRegistry` behind a `monitor.Mutex` and is installed in the supervisor's main process. Maps the RPC surface (`register`/`checkin`, keyed on caller `gid`) onto the registry, and exposes `expired`/`retrack` for the loop.
- `tests/watchdog_registry_test.toit` — host suite for the registry.
- `tests/watchdog_service_test.toit` — host suite for the provider's synchronized delegation.
- `examples/vindriktning/window.toit` — `Window` bounded deque (drop-oldest). One responsibility: keep the most-recent N samples.
- `examples/vindriktning/window_test.toit` — host suite for `Window`.

**Modify:**
- `src/node_command.toit` — add the `set-power-mode` verb + accessors.
- `src/supervisor.toit` — power-mode NVS key + drain branch; the `always-on` branch (loop, HW watchdog, WatchdogService provider, restart wiring, `with-timeout`); `start-installed` returns run-loop handles too.
- `tests/node_command_test.toit` — cover `set-power-mode` decode.
- `examples/vindriktning/vin.toit` — rewrite as a run-loop daemon (reader + report tasks, bounded window, gated checkin).

---

## Task 1: `set-power-mode` command verb

**Files:**
- Modify: `src/node_command.toit`
- Test: `tests/node_command_test.toit`

- [ ] **Step 1: Write the failing test** — append to `main` in `tests/node_command_test.toit`:

```toit
  // set-power-mode does not touch the goal; it exposes its mode.
  spm := NodeCommand.decode "{\"verb\":\"set-power-mode\",\"mode\":\"always-on\"}".to-byte-array
  expect spm.is-set-power-mode
  expect-equals "always-on" spm.mode
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/node_command_test.toit`
Expected: FAIL — `is-set-power-mode`/`mode` not defined.

- [ ] **Step 3: Add the verb constant, predicate, and accessor** in `src/node_command.toit`.

After `VERB-SET ::= "set"` add:

```toit
VERB-SET-POWER-MODE ::= "set-power-mode"
```

In class `NodeCommand`, alongside the other accessors/predicates add:

```toit
  is-set-power-mode -> bool: return verb == VERB-SET-POWER-MODE
  mode -> string?: return args.get "mode"
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/node_command_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/node_command.toit tests/node_command_test.toit
git commit -m "feat(node_command): add set-power-mode verb"
```

---

## Task 2: Persist power mode + drain it in the supervisor

The supervisor stores the power mode in its NVS bucket and applies the verb while draining commands, exactly like `set-console`. No host unit test (NVS + transport are device-side); verified on hardware in Task 6's HW check and exercised by the always-on branch.

**Files:**
- Modify: `src/supervisor.toit`

- [ ] **Step 1: Add the NVS key + default constant.** After `CONSOLE-KEY ::= "console_forward"` add:

```toit
POWER-MODE-KEY ::= "power_mode"
POWER-MODE-DEEP-SLEEP ::= "deep-sleep"
POWER-MODE-ALWAYS-ON ::= "always-on"
```

- [ ] **Step 2: Drain the verb.** In `poll-and-reconcile`, in the command-dispatch `if/else` chain, add a branch after the `is-set-console` branch:

```toit
      else if command.is-set-power-mode:
        mode := command.mode
        bucket[POWER-MODE-KEY] = mode
        print "supervisor: power mode now $mode"
```

- [ ] **Step 3: Verify it compiles.**

Run: `toit compile -s -o /tmp/sup.snapshot src/supervisor.toit`
Expected: compiles with no errors (it imports unresolved `main` deps only via the package; if it errors on missing `main`, instead run `toit analyze src/supervisor.toit`).

- [ ] **Step 4: Commit**

```bash
git add src/supervisor.toit
git commit -m "feat(supervisor): persist + drain set-power-mode (default deep-sleep)"
```

---

## Task 3: WatchdogRegistry (pure liveness logic)

Tracks managed run-loop payloads by name. A payload is `track`ed when its container starts, `arm`ed when it registers a deadline, and refreshed on each `checkin`. `expired` returns the names that are armed, overdue, and still under the restart cap. `retrack` updates an entry after a restart (new gid, cleared arm, bumped count). The clock (`now-us`) is always passed in, so tests are deterministic.

**Files:**
- Create: `src/watchdog_registry.toit`
- Test: `tests/watchdog_registry_test.toit`

- [ ] **Step 1: Write the failing test** — create `tests/watchdog_registry_test.toit`:

```toit
import expect show *
import nodus.watchdog_registry show WatchdogRegistry

main:
  // An armed payload that checks in on time is not expired.
  reg := WatchdogRegistry --max-restarts=3
  reg.track "vin" 100                    // container started, gid=100
  expect (reg.arm 100 1000 0)            // register: deadline 1000ms, t=0us
  expect-equals [] (reg.expired 500_000) // 0.5s < 1s deadline
  expect (reg.checkin 100 600_000)       // checkin at 0.6s
  expect-equals [] (reg.expired 1_400_000) // 0.8s since last checkin < 1s

  // Past the deadline with no checkin -> expired.
  expect-equals ["vin"] (reg.expired 1_700_000) // 1.1s since last checkin > 1s

  // An unarmed (never-registered) payload is never watched.
  reg2 := WatchdogRegistry --max-restarts=3
  reg2.track "svc" 200
  expect-equals [] (reg2.expired 9_999_999)

  // checkin/arm for an unknown gid is a no-op returning false.
  expect-not (reg2.checkin 999 0)
  expect-not (reg2.arm 999 1000 0)

  // retrack after a restart: new gid, disarmed, count bumped; restart cap halts.
  reg3 := WatchdogRegistry --max-restarts=2
  reg3.track "vin" 1
  reg3.arm 1 1000 0
  expect-equals ["vin"] (reg3.expired 2_000_000)
  reg3.retrack "vin" 2 2_000_000        // restart #1, new gid=2
  expect-equals [] (reg3.expired 2_500_000) // disarmed until re-register
  reg3.arm 2 1000 2_500_000
  expect-equals ["vin"] (reg3.expired 4_000_000)
  reg3.retrack "vin" 3 4_000_000        // restart #2 -> hits cap
  reg3.arm 3 1000 4_000_000
  expect-equals [] (reg3.expired 6_000_000) // over cap: give up, never expired again
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/watchdog_registry_test.toit`
Expected: FAIL — cannot find package file `watchdog_registry`.

- [ ] **Step 3: Implement** `src/watchdog_registry.toit`:

```toit
// device/watchdog_registry.toit — pure liveness bookkeeping for managed run-loop
// payloads. No device dependencies: the clock is passed in (now-us) so the logic is
// host-testable. The WatchdogServiceProvider wraps this behind a mutex; the supervisor
// loop calls `expired`/`retrack`. Identity across the RPC boundary is the caller gid.

/** One managed payload's liveness state. */
class Entry:
  gid/int                       // current container gid (the RPC caller identity)
  deadline-ms/int := 0          // max silence before a checkin is overdue
  last-checkin-us/int := 0
  armed/bool := false           // true once the payload has registered a deadline
  restart-count/int := 0
  constructor --.gid:

/**
Tracks managed run-loop payloads by name. A payload is watched only after it has
  $arm-ed (registered) a deadline; it is restarted at most $max-restarts_ times.
*/
class WatchdogRegistry:
  entries_/Map ::= {:}          // name/string -> Entry
  max-restarts_/int
  constructor --max-restarts/int=3: max-restarts_ = max-restarts

  /** Records that a managed container for $name started with caller id $gid. */
  track name/string gid/int -> none:
    entries_[name] = Entry --gid=gid

  /** Registers $gid's checkin $deadline-ms and starts watching it. False if gid unknown. */
  arm gid/int deadline-ms/int now-us/int -> bool:
    e := find-by-gid_ gid
    if not e: return false
    e.deadline-ms = deadline-ms
    e.last-checkin-us = now-us
    e.armed = true
    return true

  /** Refreshes $gid's last-checkin time. False if gid unknown. */
  checkin gid/int now-us/int -> bool:
    e := find-by-gid_ gid
    if not e: return false
    e.last-checkin-us = now-us
    return true

  /** Names that are armed, overdue at $now-us, and still under the restart cap. */
  expired now-us/int -> List:
    result := []
    entries_.do: | name/string e/Entry |
      if e.armed and e.restart-count < max-restarts_:
        if (now-us - e.last-checkin-us) > (e.deadline-ms * 1000): result.add name
    return result

  /** After restarting $name: adopt $new-gid, disarm (await re-register), bump the count. */
  retrack name/string new-gid/int now-us/int -> none:
    e := entries_.get name --if-absent=: return
    e.gid = new-gid
    e.last-checkin-us = now-us
    e.armed = false
    e.restart-count++

  find-by-gid_ gid/int -> Entry?:
    entries_.do: | _ e/Entry | if e.gid == gid: return e
    return null
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/watchdog_registry_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/watchdog_registry.toit tests/watchdog_registry_test.toit
git commit -m "feat(watchdog): pure liveness registry (track/arm/checkin/expired/retrack)"
```

---

## Task 4: WatchdogService (RPC surface + mutex)

A southbound service mirroring `TelemetryService`/`ControlService`. Payloads call `register --deadline-ms` (once) and `checkin` (periodically); the provider maps the caller `gid` (passed to `handle`) onto the registry, all guarded by a `monitor.Mutex` because the handler tasks and the supervisor loop touch the registry concurrently. The loop calls `expired`/`retrack` through the same mutex.

**Files:**
- Create: `src/watchdog_service.toit`
- Test: `tests/watchdog_service_test.toit`

- [ ] **Step 1: Write the failing test** — create `tests/watchdog_service_test.toit`:

```toit
import expect show *
import nodus.watchdog_service show WatchdogServiceProvider

main:
  // The provider delegates the RPC surface onto the registry, keyed on gid.
  p := WatchdogServiceProvider --max-restarts=3
  p.track "vin" 100
  expect (p.arm 100 1000 0)               // register
  expect-equals [] (p.expired 500_000)
  expect (p.checkin 100 600_000)
  expect-equals ["vin"] (p.expired 1_700_000)
  p.retrack "vin" 101 1_700_000           // simulate a restart with a new gid
  expect-equals [] (p.expired 2_000_000)  // disarmed until re-register
  expect (p.arm 101 1000 2_000_000)
  expect-equals ["vin"] (p.expired 3_200_000)
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/watchdog_service_test.toit`
Expected: FAIL — cannot find package file `watchdog_service`.

- [ ] **Step 3: Implement** `src/watchdog_service.toit`:

```toit
// device/watchdog_service.toit — the device-wide payload-liveness API. A run-loop
// payload opens a WatchdogServiceClient, calls `register` once and `checkin`
// periodically. The provider (installed by the supervisor in its MAIN process, so it
// can hold/restart Container handles) records liveness in a WatchdogRegistry keyed on
// the caller gid. The supervisor loop calls `expired`/`retrack`. A monitor.Mutex
// serializes the handler tasks against the loop task.
import monitor
import system.services
import .watchdog_registry show WatchdogRegistry

interface WatchdogService:
  static SELECTOR ::= services.ServiceSelector
      --uuid="b2f7c4a1-8e6d-4a3b-9f0c-1d2e3a4b5c6d"
      --major=1
      --minor=0
  /** Registers this payload's liveness $deadline-ms; call once before checking in. */
  register deadline-ms/int -> none
  static REGISTER-INDEX ::= 0

  /** Proves liveness; call more often than the registered deadline. */
  checkin -> none
  static CHECKIN-INDEX ::= 1

class WatchdogServiceClient extends services.ServiceClient implements WatchdogService:
  static SELECTOR ::= WatchdogService.SELECTOR
  constructor selector/services.ServiceSelector=SELECTOR:
    assert: selector.matches SELECTOR
    super selector

  register deadline-ms/int -> none: invoke_ WatchdogService.REGISTER-INDEX deadline-ms
  checkin -> none: invoke_ WatchdogService.CHECKIN-INDEX null

class WatchdogServiceProvider extends services.ServiceProvider
    implements services.ServiceHandler:
  registry_/WatchdogRegistry
  mutex_/monitor.Mutex ::= monitor.Mutex
  constructor --max-restarts/int=3:
    registry_ = WatchdogRegistry --max-restarts=max-restarts
    super "porta/watchdog" --major=1 --minor=0
    provides WatchdogService.SELECTOR --handler=this

  // The framework passes the calling container's gid; that is the payload identity.
  handle index/int arguments/any --gid/int --client/int -> any:
    if index == WatchdogService.REGISTER-INDEX:
      arm gid arguments Time.monotonic-us
      return null
    if index == WatchdogService.CHECKIN-INDEX:
      checkin gid Time.monotonic-us
      return null
    unreachable

  // Synchronized registry surface (handler tasks + supervisor loop share the registry).
  track name/string gid/int -> none: mutex_.do: registry_.track name gid
  arm gid/int deadline-ms/int now-us/int -> bool: return mutex_.do: registry_.arm gid deadline-ms now-us
  checkin gid/int now-us/int -> bool: return mutex_.do: registry_.checkin gid now-us
  expired now-us/int -> List: return mutex_.do: registry_.expired now-us
  retrack name/string new-gid/int now-us/int -> none: mutex_.do: registry_.retrack name new-gid now-us
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/watchdog_service_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/watchdog_service.toit tests/watchdog_service_test.toit
git commit -m "feat(watchdog): WatchdogService RPC surface (register/checkin, gid-keyed)"
```

---

## Task 5: Supervisor always-on branch

Device code (link, containers, HW watchdog) — not host-unit-testable; verified on hardware in Task 6. `main` reads the power mode and, when `always-on`, runs the loop instead of the deep-sleep pass. The `WatchdogServiceProvider` is installed in the main process so its `expired`/`retrack` operate on the same `Container` handles the loop restarts.

**Files:**
- Modify: `src/supervisor.toit`

- [ ] **Step 1: Add the always-on constants.** After `MAX-AWAKE ::= Duration --s=20` add:

```toit
/** Always-on northbound window cadence. */
REPORT-INTERVAL-S ::= 60
/** Per-step graceful caps inside the always-on loop (seconds). */
LINK-CAP-S ::= 15
POLL-CAP-S ::= 30
FLUSH-CAP-S ::= 20
/** HW-watchdog margin beyond the worst-case feed gap (seconds). */
WD-MARGIN-S ::= 30
/**
Derived: the HW watchdog is fed once per loop iteration, so its timeout must exceed
  the longest legitimate gap between feeds — a full window's sleep plus every per-step
  cap — plus margin. Never a magic number.
*/
WD-TIMEOUT-MS ::= (REPORT-INTERVAL-S + LINK-CAP-S + POLL-CAP-S + FLUSH-CAP-S + WD-MARGIN-S) * 1000
LINK-CAP ::= Duration --s=LINK-CAP-S
POLL-CAP ::= Duration --s=POLL-CAP-S
FLUSH-CAP ::= Duration --s=FLUSH-CAP-S
REPORT-INTERVAL ::= Duration --s=REPORT-INTERVAL-S
/** Payload checkin deadline armed for managed run-loop apps (ms). */
CHECKIN-DEADLINE-MS ::= 200_000
```

- [ ] **Step 2: Import what the branch needs.** Add to the import block at the top:

```toit
import net
import .watchdog_service show WatchdogServiceProvider
```

(`esp32`, `system.containers`, `system.storage` are already imported.)

- [ ] **Step 3: Branch `main` on the power mode.** Replace the body of `main` from the `run-once-handles := start-installed inventory` line through the final `esp32.deep-sleep` call with a power-mode branch. The full revised tail of `main`:

```toit
  power-mode := bucket.get POWER-MODE-KEY --if-absent=: POWER-MODE-DEEP-SLEEP
  if power-mode == POWER-MODE-ALWAYS-ON:
    run-always-on bucket inventory id poll-interval-s store
    return   // unreachable: the always-on loop never returns

  // --- deep-sleep mode (default, unchanged) ---
  run-once-handles := start-installed inventory
  arm-wakeups inventory
  if run-once-handles.is-empty:
    print "supervisor: observing for $OBSERVE"
    sleep OBSERVE
  else:
    print "supervisor: waiting on $(run-once-handles.size) run-once payload(s) (cap $MAX-AWAKE)"
    e := catch:
      with-timeout MAX-AWAKE:
        run-once-handles.do: | c/containers.Container | c.wait
    if e:
      print "supervisor: payload cap hit after $MAX-AWAKE ($e) — proceeding to sleep"
    else:
      print "supervisor: run-once payload(s) finished; proceeding to sleep"
  if (bucket.get CONSOLE-KEY --if-absent=: false): flush-telemetry_ id
  print "supervisor: deep-sleeping for $(poll-interval-s)s"
  esp32.deep-sleep (Duration --s=poll-interval-s)
```

- [ ] **Step 4: Make `start-installed` also return run-loop handles by name.** The deep-sleep path needs the run-once list unchanged, but the always-on path needs every started container keyed by name. Add a sibling that returns a `name → Container` map for run-loop apps:

```toit
/**
Like $start-installed but for always-on mode: starts every installed app and returns
  a name → $containers.Container map of the run-loop apps, so the supervisor can track
  and restart them via the WatchdogService. Run-once apps are started and dropped.
*/
start-installed-managed inventory/Inventory -> Map:
  managed := {:}
  inventory.apps.do: | name/string a/InstalledApp |
    container/containers.Container? := null
    e := catch --trace: container = containers.start a.id
    if e: print "supervisor: could not start $name ($a.id): $e"
    else:
      print "supervisor: started $name ($a.id, $a.lifecycle, gid=$container.gid)"
      if a.lifecycle != LIFECYCLE-RUN-ONCE: managed[name] = container
  return managed
```

(Add `import .goal_state show GoalState LIFECYCLE-RUN-ONCE` already present — `LIFECYCLE-RUN-ONCE` is imported.)

- [ ] **Step 5: Implement the always-on loop.** Add:

```toit
/**
Always-on supervisor: never deep-sleeps. Brings the link up once, starts payloads,
  installs the WatchdogService provider in THIS process (so it holds the Container
  handles to restart), then loops one supervised northbound window per REPORT-INTERVAL.
  The HW watchdog is fed each iteration as the whole-process backstop; every blocking
  call is capped with with-timeout so a slow gateway degrades into the next window.
*/
run-always-on bucket/storage.Bucket inventory/Inventory id/string poll-interval-s/int store/ScheduleStore -> none:
  print "supervisor: ALWAYS-ON (wd timeout $(WD-TIMEOUT-MS)ms)"
  esp32.watchdog-init --ms=WD-TIMEOUT-MS
  // Persistent link (Approach A): hold one network reference for the loop's lifetime.
  // net is reference-counted, so WiFi stays associated across windows; the per-window
  // TFTPClient.open/close inside poll-and-reconcile then only adjusts the refcount —
  // it does NOT re-associate. The loop never returns, so this reference lives forever.
  network := net.open
  wd := WatchdogServiceProvider
  wd.install

  managed := start-installed-managed inventory
  arm-wakeups inventory
  managed.do: | name/string c/containers.Container | wd.track name c.gid

  while true:
    esp32.watchdog-reset
    catch --trace:
      with-timeout POLL-CAP:
        poll-interval-s = poll-and-reconcile bucket inventory id poll-interval-s store
        store.last-poll-us = clock-us
    sweep-watchdog wd managed inventory
    catch --trace:
      with-timeout FLUSH-CAP:
        if (bucket.get CONSOLE-KEY --if-absent=: false): flush-telemetry_ id
    sleep REPORT-INTERVAL

/**
Restarts every managed payload whose checkin is overdue: stop the old container, start
  a fresh one from the same image, adopt its new gid. Best-effort and bounded by the
  registry's restart cap (after which $expired stops returning it).
*/
sweep-watchdog wd/WatchdogServiceProvider managed/Map inventory/Inventory -> none:
  (wd.expired Time.monotonic-us).do: | name/string |
    print "supervisor: payload $name missed its checkin — restarting"
    catch --trace:
      old/containers.Container? := managed.get name
      if old: old.stop
      a/InstalledApp? := inventory.apps.get name
      if a:
        fresh := containers.start a.id
        managed[name] = fresh
        wd.retrack name fresh.gid Time.monotonic-us
        print "supervisor: restarted $name (gid=$fresh.gid)"
```

Note: in always-on mode the telemetry/control providers still come from `spawn-remoting_` (called earlier in `main`); the WatchdogService provider is separate and lives in the main process by design (it needs the Container handles). The persistent link (Approach A) is realized by the held `network := net.open` reference above: because `net` is reference-counted (`TFTPClient.open`/`close` call `net.open`/`network.close`, tftp_client.toit:127/140), the supervisor's own open reference keeps WiFi associated across windows, so the per-window TFTP connect re-uses the live radio instead of re-associating. No transport-package change is required.

- [ ] **Step 6: Verify it analyzes.**

Run: `toit analyze src/supervisor.toit`
Expected: no errors.

- [ ] **Step 7: Commit**

```bash
git add src/supervisor.toit
git commit -m "feat(supervisor): always-on branch — loop, HW watchdog, WatchdogService restart"
```

---

## Task 6: vin → run-loop daemon

### Task 6a: bounded Window

**Files:**
- Create: `examples/vindriktning/window.toit`
- Test: `examples/vindriktning/window_test.toit`

- [ ] **Step 1: Write the failing test** — create `examples/vindriktning/window_test.toit`:

```toit
import expect show *
import .window show Window

main:
  w := Window 3
  expect-equals 0 w.size
  w.add 10; w.add 20
  expect-equals 2 w.size
  expect-equals [10, 20] w.values
  w.add 30; w.add 40            // over cap: oldest (10) drops
  expect-equals 3 w.size
  expect-equals [20, 30, 40] w.values
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit examples/vindriktning/window_test.toit`
Expected: FAIL — cannot find file `window`.

- [ ] **Step 3: Implement** `examples/vindriktning/window.toit`:

```toit
// examples/vindriktning/window.toit — a bounded most-recent-N sample buffer. The vin
// reader fills it from the (bursty) PM1006; the report task reads the current window.
// Never blocks waiting for exactly N frames — oldest samples drop when full.
class Window:
  cap_/int
  values_/List ::= []
  constructor .cap_:

  add value -> none:
    values_.add value
    if values_.size > cap_: values_.remove-last --at=0

  size -> int: return values_.size
  values -> List: return values_.copy
```

(If `List.remove-last --at` is unavailable, use `values_.remove --at=0` — confirm against the SDK list API during implementation; the intent is "drop index 0".)

- [ ] **Step 4: Run test to verify it passes**

Run: `toit examples/vindriktning/window_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add examples/vindriktning/window.toit examples/vindriktning/window_test.toit
git commit -m "feat(vin): bounded Window (drop-oldest)"
```

### Task 6b: rewrite vin as a daemon

**Files:**
- Modify: `examples/vindriktning/vin.toit`

- [ ] **Step 1: Rewrite** `examples/vindriktning/vin.toit`:

```toit
// examples/vindriktning/vin.toit — VINDRIKTNING (PM1006) air-quality payload, run-loop.
// A reader task fills a bounded window from the (bursty) PM1006; a report task every
// REPORT-INTERVAL ships the olympic (trimmed) mean and checks in to the supervisor's
// WatchdogService — but only when a frame has arrived since the last checkin, so the
// heartbeat reflects real sensor liveness and cannot lie. Telemetry forwarding must be
// on (`gateway device set-console --on`) for values to ship.
//
// Always-on payload: never returns. Install with --lifecycle=run-loop on an always-on
// node. LED (active-low, LED-PIN): idle off, 40ms ON pulse as each frame arrives.
import gpio
import .vindriktning show Vindriktning
import .olympic show olympic-mean
import .window show Window
import nodus.telemetry_service show TelemetryServiceClient
import nodus.watchdog_service show WatchdogServiceClient

RX-PIN ::= 21
LED-PIN ::= 13
WINDOW-CAP ::= 16              // ~3-4x expected frames per interval (bursty/sparse).
REPORT-INTERVAL ::= Duration --s=60
CHECKIN-DEADLINE-MS ::= 200_000

main:
  led := gpio.Pin LED-PIN --output
  led.set 1                   // active-low: OFF — idle
  sensor := Vindriktning RX-PIN
  window := Window WINDOW-CAP
  frame-since-checkin := false

  task::                      // reader: fill the window, flag liveness
    while true:
      if sensor.next:
        window.add sensor.air-quality
        frame-since-checkin = true
        led.set 0; sleep --ms=40; led.set 1

  tel := TelemetryServiceClient
  tel.open
  wd := WatchdogServiceClient
  wd.open
  wd.register CHECKIN-DEADLINE-MS

  while true:                 // report task
    sleep REPORT-INTERVAL
    if frame-since-checkin:
      wd.checkin              // gated: only ping when the sensor is actually producing
      frame-since-checkin = false
    if window.size >= 3:      // olympic-mean requires >= 3 samples
      pm25 := olympic-mean window.values
      tel.log "vin: pm25=$pm25 (olympic of $(window.size))"
      tel.report "pm25" pm25
```

- [ ] **Step 2: Verify it compiles to a snapshot.**

Run: `toit compile -s -o /tmp/vin.snapshot examples/vindriktning/vin.toit`
Expected: compiles with no errors.

- [ ] **Step 3: Commit**

```bash
git add examples/vindriktning/vin.toit
git commit -m "feat(vin): run-loop daemon — windowed report + gated watchdog checkin"
```

---

## Task 7: Full host-suite green + hardware verification

- [ ] **Step 1: Run the full host suite.**

Run: `for t in tests/*_test.toit; do echo "== $t"; toit "$t" || break; done`
Expected: every suite prints no failure and exits 0. Also run the example suites:
`toit examples/vindriktning/olympic_test.toit && toit examples/vindriktning/window_test.toit`
Expected: PASS.

- [ ] **Step 2: Build the always-on supervisor envelope + vin image.**

Per CLAUDE.md / `host/build-envelope.sh` (point `GATEWAY-HOST` at the test gateway first, per the lifecycle memory). Build the vin image:
`toit compile -s -o vin.snapshot examples/vindriktning/vin.toit && toit tool snapshot-to-image -m32 --format=binary -o vin.bin vin.snapshot`

- [ ] **Step 3: Hardware verification (manual, on the flashed test node).** Confirm:
  1. With power mode set to `always-on` (`gateway device set-power-mode --mode=always-on` then a poll), the node **stays awake** and logs one northbound window per `REPORT-INTERVAL` — no `deep-sleeping` line.
  2. vin (installed `--lifecycle=run-loop`, `set-console --on`) reports `pm25` roughly each interval off the real PM1006 despite bursty frames.
  3. Forcing the vin reader to die (e.g. a sensor disconnect long enough to exceed `CHECKIN-DEADLINE-MS`) logs `payload vin missed its checkin — restarting` and `restarted vin` and reporting resumes.
  4. Forcing a supervisor-loop hang resets the chip via the HW watchdog; next boot `esp32.reset-reason == 6` is observable.
  5. The link stays associated across windows: the per-window poll logs show no WiFi re-association between windows (the held `net.open` keeps the radio up — Approach A). 
  6. Default (no power-mode set) still deep-sleeps exactly as before (regression check on the run-once path).

- [ ] **Step 4: Final commit / branch disposition** — per `superpowers:finishing-a-development-branch`.

---

## Self-Review

**Spec coverage:**
- §"power-mode branch" → Tasks 1, 2, 5 (verb, persistence, `main` branch). ✓
- §"always-on loop (single supervised task, persistent link)" → Task 5 (`run-always-on`; true Approach A via a held `net.open` reference keeping WiFi associated across windows — refcount-based, no transport change; see Task 5 Step 5 note). ✓
- §"WatchdogService (checkin + auto-restart)" → Tasks 3, 4, 5 (registry, RPC surface, `sweep-watchdog` stop+start). ✓
- §"anti-lying-ping" → Task 6b (`frame-since-checkin` gate). ✓
- §"restart-storm guard" → Task 3 (`max-restarts`, `expired` excludes over-cap). ✓
- §"supervisor self-liveness = HW watchdog" → Task 5 (`watchdog-init`/`watchdog-reset` per iteration; no self-checkin). ✓
- §"watchdog layering" → HW wd (Task 5) + WatchdogService (Tasks 3–5) + with-timeout (Task 5) + Container.wait+cap (deep-sleep path, untouched). ✓
- §"vin run-loop model = time-windowed periodic report" → Tasks 6a, 6b (`Window` + report task). ✓
- §"deep-sleep path must not regress" → Task 5 Step 3 keeps it byte-for-byte; Task 7 Step 3.5 verifies. ✓
- §Deferred items (validation, gateway UX, northbound restart-event shape, flush-cadence decoupling) → correctly absent (restarts are log-level in `sweep-watchdog`). ✓

**Placeholder scan:** No TBD/TODO. Two implementation-time confirmations are flagged with the exact fallback (Task 2 Step 3 `analyze` vs `compile`; Task 6a `remove-last --at` vs `remove --at`) rather than left vague.

**Type consistency:** `WatchdogRegistry` methods (`track`/`arm`/`checkin`/`expired`/`retrack`) match their calls in `WatchdogServiceProvider` and `sweep-watchdog`. `Window` (`add`/`size`/`values`) matches its test and vin usage. `is-set-power-mode`/`mode` match between `node_command` and the supervisor drain branch. `WatchdogServiceClient` (`register`/`checkin`) matches vin usage. ✓
