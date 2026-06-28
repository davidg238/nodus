# Profile verb — node side (nodus) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make a nodus node honour porta's `profile start`/`stop` verb — run the Toit profiler *inside the app container* (cooperative opt-in shim), ship the encoded result back via `profile?id=` WRQ, and stop silently mislabelling unknown verbs.

**Architecture:** Two supervisor-hosted services (in `spawn-remoting_`, siblings of `ControlService`): `ProfileControlService` carries the armed goal from the command-drain (supervisor as write-client) to the app (read-client); `ProfileResultService` buffers the app's encoded blob (app as write-client) for the supervisor to drain + WRQ (supervisor as read-client, exactly like `flush-telemetry_`). An app links the `nodus.profiling` shim — `profilable` (run-loop watcher task) or `profile-wake` (deep-sleep single-wake wrap) — to actually profile. The goal lives in the remoting process heap, which dies on deep-sleep → one-shot semantics come for free.

**Tech Stack:** Toit (SDK `^2.0.0-alpha.192`), `system.services` RPC, the SDK `Profiler` (`core/utils.toit`), the `tftp` package transport (`client.put` = WRQ). Host tests run with `jag toit run tests/<f>.toit`.

## Global Constraints

- **Spec:** `docs/superpowers/specs/2026-06-28-profile-node-side-design.md`. Coordination note (porta-side, do not implement here): `docs/specs/porta-coordination-profile-timeout.md`.
- **No new wire fields.** porta already sends `profile start`/`stop` (`{"verb":"profile","name","action","duration_s"[,"continuous"]}`) and ingests the raw blob at `profile?id=<mac>`. The node parses these and returns raw `Profiler.encode` bytes verbatim — nothing else on the wire.
- **`duration_s` is a maximum cap, not a fill-to target.** No minimum.
- **porta never parses the blob.** The node ships `Profiler.encode` bytes unmodified; decode is a node dev-tool concern, out of scope.
- **Copyright header** on every new file: `// Copyright (c) 2026 Ekorau LLC`.
- **Two-space indentation**, no tabs. Follow the existing service files (`src/control_service.toit`, `src/telemetry_service.toit`) for style.
- **Test runner:** `jag toit run tests/<name>_test.toit` (exit 0 = pass). Supervisor changes are gated by `jag toit compile -s -o /tmp/sv.snapshot src/supervisor.toit` (the supervisor is its own `main:` entrypoint; it is not host-unit-testable).
- **Reserved service UUIDs** (generated for this feature, do not reuse elsewhere): ProfileControlService = `6d31f335-0928-4558-9598-961c0d955789`; ProfileResultService = `9659f33d-04b2-4e14-9ac2-2f49e3c2d2ba`.

---

### Task 1: `node_command` — profile verb decode + honest dispatch accessors

**Files:**
- Modify: `src/node_command.toit`
- Test: `tests/node_command_test.toit`

**Interfaces:**
- Consumes: nothing (leaf).
- Produces: `VERB-PROFILE/string`; `NodeCommand` gains `is-run -> bool`, `is-stop -> bool`, `is-profile -> bool`, `action -> string?`, `duration-s -> int` (default 0), `continuous -> bool` (default false). (`name` already exists and returns the `name` arg.)

- [ ] **Step 1: Write the failing test** — append to `tests/node_command_test.toit` (before the final `print`, inside `main`):

```toit
  // profile start: verb + accessors decode; duration_s/continuous carried.
  ps := NodeCommand.decode "{\"verb\":\"profile\",\"name\":\"app\",\"action\":\"start\",\"duration_s\":15,\"continuous\":true}".to-byte-array
  expect ps.is-profile
  expect-not ps.is-run
  expect-not ps.is-stop
  expect-equals "app" ps.name
  expect-equals "start" ps.action
  expect-equals 15 ps.duration-s
  expect-equals true ps.continuous

  // profile stop: action stop, defaults for the start-only fields.
  pstop := NodeCommand.decode "{\"verb\":\"profile\",\"name\":\"app\",\"action\":\"stop\"}".to-byte-array
  expect pstop.is-profile
  expect-equals "stop" pstop.action
  expect-equals 0 pstop.duration-s
  expect-equals false pstop.continuous

  // run/stop predicates (used by the supervisor's honest dispatch).
  expect (NodeCommand.decode "{\"verb\":\"run\",\"name\":\"x\",\"crc\":1,\"size\":1}".to-byte-array).is-run
  expect (NodeCommand.decode "{\"verb\":\"stop\",\"name\":\"x\"}".to-byte-array).is-stop
```

- [ ] **Step 2: Run test to verify it fails**

Run: `jag toit run tests/node_command_test.toit`
Expected: FAIL — compile error, `is-profile`/`action`/`duration-s`/`continuous`/`is-run`/`is-stop` not defined.

- [ ] **Step 3: Write minimal implementation** — in `src/node_command.toit`, add the verb constant after line 14 (`VERB-REBOOT ::= "reboot"`):

```toit
VERB-PROFILE ::= "profile"
```

and add these accessors to the `NodeCommand` class, after the existing `mode` accessor (line 40):

```toit
  is-run -> bool: return verb == VERB-RUN
  is-stop -> bool: return verb == VERB-STOP
  is-profile -> bool: return verb == VERB-PROFILE
  action -> string?: return args.get "action"
  duration-s -> int: return args.get "duration_s" --if-absent=: 0
  continuous -> bool: return args.get "continuous" --if-absent=: false
```

- [ ] **Step 4: Run test to verify it passes**

Run: `jag toit run tests/node_command_test.toit`
Expected: PASS (exit 0).

- [ ] **Step 5: Commit**

```bash
cd ~/workspaceToit/nodus
git add src/node_command.toit tests/node_command_test.toit
git commit -m "feat(node_command): profile verb decode + run/stop predicates"
```

---

### Task 2: `ProfileControlService` — goal / arm / disarm

**Files:**
- Create: `src/profile_service.toit`
- Test: `tests/profile_service_test.toit`

**Interfaces:**
- Consumes: `system.services`.
- Produces: `ProfileControlService` (interface), `ProfileControlServiceClient`, `ProfileControlServiceProvider`. Client API: `goal app/string -> Map?` (null when disarmed; else `{"action":"start","duration_s":int,"continuous":bool,"run_id":int}`); `arm app/string --duration-s/int --continuous/bool --run-id/int -> none`; `disarm app/string -> none`.

- [ ] **Step 1: Write the failing test** — create `tests/profile_service_test.toit`:

```toit
// Copyright (c) 2026 Ekorau LLC

// tests/profile_service_test.toit — the profile control + result services.
import expect show *
import nodus.profile_service show
    ProfileControlServiceClient ProfileControlServiceProvider

main:
  spawn::
    provider := ProfileControlServiceProvider
    provider.install
    sleep (Duration --s=2)
    provider.uninstall
  sleep --ms=200  // let the provider register before we open a client.

  client := ProfileControlServiceClient
  client.open
  // Disarmed → null.
  expect-null (client.goal "app")
  // Arm → goal carries the commanded window + run_id.
  client.arm "app" --duration-s=15 --continuous=true --run-id=7
  g := client.goal "app"
  expect-equals "start" g["action"]
  expect-equals 15 g["duration_s"]
  expect-equals true g["continuous"]
  expect-equals 7 g["run_id"]
  // A different app is independent.
  expect-null (client.goal "other")
  // Disarm → back to null.
  client.disarm "app"
  expect-null (client.goal "app")
  client.close
  print "profile control service OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `jag toit run tests/profile_service_test.toit`
Expected: FAIL — `nodus.profile_service` does not exist.

- [ ] **Step 3: Write minimal implementation** — create `src/profile_service.toit`:

```toit
// Copyright (c) 2026 Ekorau LLC

// src/profile_service.toit — the profile control + result services, hosted by the
// supervisor in spawn-remoting_ (siblings of ControlService). ProfileControlService
// carries the armed profile goal: the supervisor command-drain writes it (arm/disarm
// as a client), the app reads it (goal as a client). The goal lives in this provider's
// heap, which dies on deep-sleep — so an armed deep-sleep node profiles exactly one
// wake and re-arms only on a fresh `profile start` command.
import system.services

interface ProfileControlService:
  static SELECTOR ::= services.ServiceSelector
      --uuid="6d31f335-0928-4558-9598-961c0d955789"
      --major=1
      --minor=0
  /** The armed goal for $app, or null when disarmed. */
  goal app/string -> Map?
  static GOAL-INDEX ::= 0
  /** Arms $app for one profile run (supervisor → provider). */
  arm app/string --duration-s/int --continuous/bool --run-id/int -> none
  static ARM-INDEX ::= 1
  /** Clears $app's armed goal (supervisor → provider). */
  disarm app/string -> none
  static DISARM-INDEX ::= 2

class ProfileControlServiceClient extends services.ServiceClient implements ProfileControlService:
  static SELECTOR ::= ProfileControlService.SELECTOR
  constructor selector/services.ServiceSelector=SELECTOR:
    assert: selector.matches SELECTOR
    super selector

  goal app/string -> Map?: return invoke_ ProfileControlService.GOAL-INDEX app
  arm app/string --duration-s/int --continuous/bool --run-id/int -> none:
    invoke_ ProfileControlService.ARM-INDEX [app, duration-s, continuous, run-id]
  disarm app/string -> none: invoke_ ProfileControlService.DISARM-INDEX app

class ProfileControlServiceProvider extends services.ServiceProvider
    implements ProfileControlService services.ServiceHandler:
  goals_/Map ::= {:}   // app -> {"action","duration_s","continuous","run_id"}
  constructor:
    super "porta/profile-control" --major=1 --minor=0
    provides ProfileControlService.SELECTOR --handler=this

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == ProfileControlService.GOAL-INDEX: return goal arguments
    if index == ProfileControlService.ARM-INDEX:
      return arm arguments[0] --duration-s=arguments[1] --continuous=arguments[2] --run-id=arguments[3]
    if index == ProfileControlService.DISARM-INDEX: return disarm arguments
    unreachable

  goal app/string -> Map?: return goals_.get app
  arm app/string --duration-s/int --continuous/bool --run-id/int -> none:
    goals_[app] = {"action": "start", "duration_s": duration-s, "continuous": continuous, "run_id": run-id}
  disarm app/string -> none: goals_.remove app
```

- [ ] **Step 4: Run test to verify it passes**

Run: `jag toit run tests/profile_service_test.toit`
Expected: PASS (exit 0, prints "profile control service OK").

- [ ] **Step 5: Commit**

```bash
cd ~/workspaceToit/nodus
git add src/profile_service.toit tests/profile_service_test.toit
git commit -m "feat(profile_service): ProfileControlService goal/arm/disarm"
```

---

### Task 3: `ProfileResultService` — submit / drain

**Files:**
- Modify: `src/profile_service.toit`
- Test: `tests/profile_service_test.toit` (extend)

**Interfaces:**
- Consumes: `system.services`.
- Produces: `ProfileResultService` (interface), `ProfileResultServiceClient`, `ProfileResultServiceProvider`. Client API: `submit app/string blob/ByteArray -> none` (app → provider); `drain -> List` (supervisor → provider; returns a list of `{"app":string,"blob":ByteArray}` and empties the buffer).

- [ ] **Step 1: Write the failing test** — extend `tests/profile_service_test.toit`. Add the import to the existing `import nodus.profile_service show ...` line:

```toit
import nodus.profile_service show
    ProfileControlServiceClient ProfileControlServiceProvider
    ProfileResultServiceClient ProfileResultServiceProvider
```

and append a second scenario before the final `print` in `main`:

```toit
  // --- result service: submit buffers, drain returns + empties ---
  spawn::
    rprovider := ProfileResultServiceProvider
    rprovider.install
    sleep (Duration --s=2)
    rprovider.uninstall
  sleep --ms=200

  rclient := ProfileResultServiceClient
  rclient.open
  expect-equals 0 rclient.drain.size            // nothing buffered yet
  rclient.submit "app" #[1, 2, 3]
  rclient.submit "app" #[4, 5]
  out := rclient.drain
  expect-equals 2 out.size
  expect-equals "app" out[0]["app"]
  expect-bytes-equal #[1, 2, 3] out[0]["blob"]
  expect-bytes-equal #[4, 5] out[1]["blob"]
  expect-equals 0 rclient.drain.size            // drain emptied the buffer
  rclient.close
```

- [ ] **Step 2: Run test to verify it fails**

Run: `jag toit run tests/profile_service_test.toit`
Expected: FAIL — `ProfileResultServiceClient`/`Provider` not defined.

- [ ] **Step 3: Write minimal implementation** — append to `src/profile_service.toit`:

```toit
interface ProfileResultService:
  static SELECTOR ::= services.ServiceSelector
      --uuid="9659f33d-04b2-4e14-9ac2-2f49e3c2d2ba"
      --major=1
      --minor=0
  /** Hands the supervisor app $app's encoded profile $blob for northbound delivery. */
  submit app/string blob/ByteArray -> none
  static SUBMIT-INDEX ::= 0
  /** Returns buffered {"app","blob"} results and empties the buffer (supervisor → provider). */
  drain -> List
  static DRAIN-INDEX ::= 1

class ProfileResultServiceClient extends services.ServiceClient implements ProfileResultService:
  static SELECTOR ::= ProfileResultService.SELECTOR
  constructor selector/services.ServiceSelector=SELECTOR:
    assert: selector.matches SELECTOR
    super selector

  submit app/string blob/ByteArray -> none: invoke_ ProfileResultService.SUBMIT-INDEX [app, blob]
  drain -> List: return invoke_ ProfileResultService.DRAIN-INDEX null

class ProfileResultServiceProvider extends services.ServiceProvider
    implements ProfileResultService services.ServiceHandler:
  pending_/List := []
  constructor:
    super "porta/profile-result" --major=1 --minor=0
    provides ProfileResultService.SELECTOR --handler=this

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == ProfileResultService.SUBMIT-INDEX: return submit arguments[0] arguments[1]
    if index == ProfileResultService.DRAIN-INDEX: return drain
    unreachable

  submit app/string blob/ByteArray -> none: pending_.add {"app": app, "blob": blob}
  drain -> List:
    out := pending_
    pending_ = []
    return out
```

- [ ] **Step 4: Run test to verify it passes**

Run: `jag toit run tests/profile_service_test.toit`
Expected: PASS (exit 0).

- [ ] **Step 5: Commit**

```bash
cd ~/workspaceToit/nodus
git add src/profile_service.toit tests/profile_service_test.toit
git commit -m "feat(profile_service): ProfileResultService submit/drain"
```

---

### Task 4: `nodus.profiling` shim — deep-sleep `profile-wake`

**Files:**
- Create: `src/profiling.toit`
- Test: `tests/profiling_test.toit`

**Interfaces:**
- Consumes: `ProfileControlServiceClient`, `ProfileResultServiceClient` (Task 2/3), SDK `Profiler`.
- Produces: `profile-wake app/string [block] -> any` — checks the goal once; if armed, profiles `block` (whole wake), submits the encoded result, returns the block's value; if disarmed, just runs `block`. Also `PROFILE-CUTOFF/int` constant.

- [ ] **Step 1: Write the failing test** — create `tests/profiling_test.toit`:

```toit
// Copyright (c) 2026 Ekorau LLC

// tests/profiling_test.toit — the app-side opt-in profiling shim.
import expect show *
import nodus.profile_service show
    ProfileControlServiceClient ProfileControlServiceProvider
    ProfileResultServiceClient ProfileResultServiceProvider
import nodus.profiling show profile-wake

main:
  spawn::
    pc := ProfileControlServiceProvider
    pc.install
    pr := ProfileResultServiceProvider
    pr.install
    sleep (Duration --s=3)
  sleep --ms=200

  drainer := ProfileResultServiceClient
  drainer.open

  // Disarmed: the block runs, nothing is submitted.
  ran := false
  r1 := profile-wake "app": ran = true; 42
  expect ran
  expect-equals 42 r1
  expect-equals 0 drainer.drain.size

  // Armed: the block runs AND a non-empty blob is submitted for the app.
  arm := ProfileControlServiceClient
  arm.open
  arm.arm "app" --duration-s=10 --continuous=false --run-id=1
  arm.close
  ran2 := false
  r2 := profile-wake "app": (for i := 0; i < 50000; i++: ran2 = true); 99
  expect ran2
  expect-equals 99 r2
  out := drainer.drain
  expect-equals 1 out.size
  expect-equals "app" out[0]["app"]
  expect (out[0]["blob"].size > 0)
  drainer.close
  print "profile-wake OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `jag toit run tests/profiling_test.toit`
Expected: FAIL — `nodus.profiling` does not exist.

- [ ] **Step 3: Write minimal implementation** — create `src/profiling.toit`:

```toit
// Copyright (c) 2026 Ekorau LLC

// src/profiling.toit — the app-side opt-in profiling shim. An app links one of these
// to cooperate with porta's profile verb (the supervisor cannot transparently profile
// another container's process; the Toit Profiler is per-process). Both entry points
// read the armed goal from ProfileControlService and submit the encoded result to
// ProfileResultService; they differ only in WHEN they read the goal and what they wrap:
//   profile-wake  — deep-sleep apps: check once at wake start, wrap the wake, submit
//                   before sleep.
//   profilable    — run-loop apps: a background task that polls the goal and profiles a
//                   bounded window whenever a fresh run is armed.
import .profile_service show ProfileControlServiceClient ProfileResultServiceClient

/** Profiler cutoff in per-mille (entries below this share are dropped). Matches the SDK default. */
PROFILE-CUTOFF ::= 10

/**
Deep-sleep apps: wraps a single wake's $block. Reads the profile goal for $app once; if
  armed, profiles $block end-to-end and submits the encoded result before returning. If
  disarmed, runs $block unprofiled. Returns $block's value either way.

duration_s is advisory here — a deep-sleep wake is naturally bounded by the app's own
  work, so the whole wake is profiled (the cap matters only for the run-loop watcher).
*/
profile-wake app/string [block] -> any:
  control := ProfileControlServiceClient
  control.open
  g/Map? := null
  try:
    g = control.goal app
  finally:
    control.close
  if g == null: return block.call

  Profiler.install true
  result/any := null
  try:
    Profiler.start
    result = block.call
  finally:
    Profiler.stop
  blob := Profiler.encode app PROFILE-CUTOFF
  Profiler.uninstall
  submit-result_ app blob
  return result

/** Submits $blob for $app to the supervisor's ProfileResultService. */
submit-result_ app/string blob/ByteArray -> none:
  results := ProfileResultServiceClient
  results.open
  try:
    results.submit app blob
  finally:
    results.close
```

- [ ] **Step 4: Run test to verify it passes**

Run: `jag toit run tests/profiling_test.toit`
Expected: PASS (exit 0, prints "profile-wake OK").

- [ ] **Step 5: Commit**

```bash
cd ~/workspaceToit/nodus
git add src/profiling.toit tests/profiling_test.toit
git commit -m "feat(profiling): deep-sleep profile-wake shim"
```

---

### Task 5: `nodus.profiling` shim — run-loop `profilable` watcher

**Files:**
- Modify: `src/profiling.toit`
- Test: `tests/profiling_test.toit` (extend)

**Interfaces:**
- Consumes: `submit-result_` + `PROFILE-CUTOFF` (Task 4), `ProfileControlServiceClient`, SDK `Profiler`.
- Produces: `profilable app/string -> none` — spawns a background task that polls the goal and, on each fresh `run_id`, profiles for `min(duration_s, …)` (default `DEFAULT-PROFILE-S` when `duration_s <= 0`) and submits. Also `DEFAULT-PROFILE-S/int` and `PROFILE-POLL-MS/int` constants.

- [ ] **Step 1: Write the failing test** — extend `tests/profiling_test.toit`. First add `profilable` to the shim import:

```toit
import nodus.profiling show profile-wake profilable
```

Then **bump the spawned provider's lifetime** so it outlives this longer scenario: in the `spawn::` block at the top of `main`, change `sleep (Duration --s=3)` to `sleep (Duration --s=8)`. (`jag toit run` blocks until that child process exits, so the test now takes ~8s — the providers must stay registered through the 1s profile window plus poll slack below.)

Then append before the final `print` in `main`:

```toit
  // --- run-loop watcher: a fresh arm triggers exactly one profile + submit ---
  d2 := ProfileResultServiceClient
  d2.open
  profilable "loop"                       // spawns the background watcher
  sleep --ms=300                          // let it poll once while disarmed
  expect-equals 0 d2.drain.size           // disarmed → nothing

  a2 := ProfileControlServiceClient
  a2.open
  a2.arm "loop" --duration-s=1 --continuous=false --run-id=1
  a2.close
  sleep (Duration --s=2)                  // 1s profile window + poll slack
  out2 := d2.drain
  expect-equals 1 out2.size               // exactly one submit for the run
  expect-equals "loop" out2[0]["app"]
  expect (out2[0]["blob"].size > 0)
  d2.close
  print "profilable OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `jag toit run tests/profiling_test.toit`
Expected: FAIL — `profilable` not exported by `nodus.profiling`.

- [ ] **Step 3: Write minimal implementation** — in `src/profiling.toit`, add the two constants after `PROFILE-CUTOFF`:

```toit
/** Profile window used when an armed goal carries a non-positive duration_s. */
DEFAULT-PROFILE-S ::= 10
/** How often the run-loop watcher polls the profile goal. */
PROFILE-POLL-MS ::= 1000
```

and add the `profilable` function (after `profile-wake`, before `submit-result_`):

```toit
/**
Run-loop apps: spawns a background task that polls the profile goal for $app and, each
  time a fresh run is armed (a run_id it has not yet served), profiles for the commanded
  window (capped — DEFAULT-PROFILE-S when duration_s <= 0) and submits the encoded result.
  Returns immediately; the watcher lives for the app's lifetime. Idempotent per run_id, so
  a goal that stays armed is profiled once, not every poll.
*/
profilable app/string -> none:
  task::
    control := ProfileControlServiceClient
    control.open
    seen/int := -1
    while true:
      g := control.goal app
      if g != null and g["run_id"] != seen:
        seen = g["run_id"]
        dur := g["duration_s"] > 0 ? g["duration_s"] : DEFAULT-PROFILE-S
        Profiler.install true
        Profiler.start
        sleep (Duration --s=dur)
        Profiler.stop
        blob := Profiler.encode app PROFILE-CUTOFF
        Profiler.uninstall
        submit-result_ app blob
      sleep --ms=PROFILE-POLL-MS
```

- [ ] **Step 4: Run test to verify it passes**

Run: `jag toit run tests/profiling_test.toit`
Expected: PASS (exit 0, prints "profilable OK"). Note: this test takes ~5-6s (real profile windows).

- [ ] **Step 5: Commit**

```bash
cd ~/workspaceToit/nodus
git add src/profiling.toit tests/profiling_test.toit
git commit -m "feat(profiling): run-loop profilable watcher"
```

---

### Task 6: supervisor — register providers + honest dispatch + arm/disarm

**Files:**
- Modify: `src/supervisor.toit`

**Interfaces:**
- Consumes: `ProfileControlServiceClient`, `ProfileControlServiceProvider`, `ProfileResultServiceProvider` (Tasks 2/3); `is-run`/`is-stop`/`is-profile`/`action`/`duration-s`/`continuous` (Task 1).
- Produces: profile providers registered in `spawn-remoting_`; the command-drain arms/disarms on `profile`; the dispatch catch-all stops mislabelling unknown verbs. Module global `profile-run-id_`.

Gate: this task is not host-unit-testable (the supervisor needs a device + gateway). It is verified by `jag toit compile -s -o /tmp/sv.snapshot src/supervisor.toit` (must exit 0) plus on-device smoke in Task 8.

- [ ] **Step 1: Add the imports** — in `src/supervisor.toit`, beside the other `import .control_service …` (line ~36):

```toit
import .profile_service show
    ProfileControlServiceClient ProfileControlServiceProvider ProfileResultServiceProvider
```

- [ ] **Step 2: Register the providers in `spawn-remoting_`** — after `control.install` and its `print` (the line `print "supervisor: print + log + telemetry + trace + control providers registered"`, ~line 604), add:

```toit
      pc := ProfileControlServiceProvider
      pc.install
      pr := ProfileResultServiceProvider
      pr.install
```

and update that print to read `… + control + profile providers registered`.

- [ ] **Step 3: Fix the command dispatch to be honest + handle profile** — in `poll-and-reconcile`, replace the catch-all (currently lines 257-259):

```toit
      else:
        apply-to-goal goal-map command
        print "supervisor: applied $command.verb $(command.name)"
```

with:

```toit
      else if command.is-run or command.is-stop:
        apply-to-goal goal-map command
        print "supervisor: applied $command.verb $(command.name)"
      else if command.is-profile:
        apply-profile command
        print "supervisor: profile $(command.action) $(command.name)"
      else:
        print "supervisor: ignored unknown verb $command.verb"
```

- [ ] **Step 4: Add the `apply-profile` helper + run-id global** — add at module scope (e.g. just below `poll-and-reconcile`, near the other supervisor helpers):

```toit
// Node-internal monotonic run id stamped onto each arm so the run-loop watcher can tell
// a fresh arm from a still-standing goal. Never on the wire (porta correlates by session).
profile-run-id_ := 0

/**
Applies a `profile` command by arming or disarming the app's goal in ProfileControlService
  (the supervisor is a write-client; the remoting provider holds the goal). `start` stamps a
  fresh run id; `stop` clears the goal.
*/
apply-profile command/NodeCommand -> none:
  control := ProfileControlServiceClient
  control.open
  try:
    if command.action == "stop":
      control.disarm command.name
    else:
      profile-run-id_++
      control.arm command.name --duration-s=command.duration-s --continuous=command.continuous --run-id=profile-run-id_
  finally:
    control.close
```

- [ ] **Step 5: Compile to verify**

Run: `jag toit compile -s -o /tmp/sv.snapshot src/supervisor.toit`
Expected: exit 0, no errors.

- [ ] **Step 6: Run the full host test suite (no regressions)**

Run: `cd ~/workspaceToit/nodus && for f in tests/*_test.toit; do jag toit run "$f" >/dev/null 2>&1 && echo "ok $f" || echo "FAIL $f"; done`
Expected: all `ok`, no `FAIL`.

- [ ] **Step 7: Commit**

```bash
cd ~/workspaceToit/nodus
git add src/supervisor.toit
git commit -m "feat(supervisor): honour profile verb + honest unknown-verb dispatch"
```

---

### Task 7: supervisor — `flush-profile-results_` delivery

**Files:**
- Modify: `src/supervisor.toit`

**Interfaces:**
- Consumes: `ProfileResultServiceClient` (Task 3), `WifiTransport`/`GatewayConfig`, `transient-gateway-error` (existing).
- Produces: `flush-profile-results_ id/string gw/GatewayConfig -> none` — drains buffered results and WRQs each blob to `profile?id=<id>`; called in the deep-sleep flush path and the always-on loop's flush window.

Gate: `jag toit compile -s -o /tmp/sv.snapshot src/supervisor.toit` (exit 0) + on-device smoke (Task 8).

- [ ] **Step 1: Add `ProfileResultServiceClient` to the Task-6 import**

```toit
import .profile_service show
    ProfileControlServiceClient ProfileControlServiceProvider
    ProfileResultServiceProvider ProfileResultServiceClient
```

- [ ] **Step 2: Add the delivery helper** — next to `flush-telemetry_` (after its closing, ~line 668):

```toit
/**
Drains buffered profile results (a client call to the spawned ProfileResultService) and
  ships each as a raw "profile?id=" WRQ — the blob is porta's verbatim Profiler.encode
  bytes; porta correlates it to the node's armed session and assigns the seq. Best-effort,
  mirroring flush-telemetry_: an expected gateway transient is degraded to a WARN, anything
  else is traced. No-op (no radio bring-up) when nothing is buffered.
*/
flush-profile-results_ id/string gw/GatewayConfig -> none:
  catch --trace=(: | ex _ | not transient-gateway-error ex):
    rclient := ProfileResultServiceClient
    rclient.open
    pending := []
    try:
      pending = rclient.drain
    finally:
      rclient.close
    if pending.is-empty: return
    gw-client := (WifiTransport --host=gw.host --port=gw.port).connect
    try:
      pending.do: | p/Map |
        gw-client.put "profile?id=$id" p["blob"]
        print "supervisor: shipped profile result for $(p["app"]) ($(p["blob"].size) B)"
    finally:
      gw-client.close
```

- [ ] **Step 3: Call it in the deep-sleep path** — in `main`, right after `flush-telemetry_ bucket id gw` (~line 162):

```toit
  flush-profile-results_ id gw
```

- [ ] **Step 4: Call it in the always-on loop** — in `run-always-on`, inside the `with-timeout FLUSH-CAP:` block, on the line after `flush-transient = flush-telemetry_ bucket id gw --due=due` (~line 442):

```toit
        flush-profile-results_ id gw
```

- [ ] **Step 5: Compile to verify**

Run: `jag toit compile -s -o /tmp/sv.snapshot src/supervisor.toit`
Expected: exit 0.

- [ ] **Step 6: Run the full host suite + build example images (no regressions)**

Run:
```bash
cd ~/workspaceToit/nodus
for f in tests/*_test.toit; do jag toit run "$f" >/dev/null 2>&1 && echo "ok $f" || echo "FAIL $f"; done
for ex in vindriktning/vin chatty/chatty hello/hello clock/clock wedge/wedge; do \
  jag toit compile -s -o /tmp/b.snapshot "examples/$ex.toit" && echo "ok $ex" || echo "FAIL $ex"; done
```
Expected: all `ok`.

- [ ] **Step 7: Commit**

```bash
cd ~/workspaceToit/nodus
git add src/supervisor.toit
git commit -m "feat(supervisor): ship profile results via profile?id= WRQ"
```

---

### Task 8: example wiring + on-device integration smoke

**Files:**
- Modify: one run-loop example (recommend `examples/clock/clock.toit` or `examples/wedge/wedge.toit` — pick whichever already runs a long-lived loop) — add `profilable`.

**Interfaces:**
- Consumes: `profilable` (Task 5). This task is the end-to-end verification vehicle; it has no host unit test.

- [ ] **Step 1: Wire the shim into one run-loop example** — at the top of the chosen example's `main`, add (matching the app's own name as porta knows it):

```toit
import nodus.profiling show profilable
// … inside main, before the run loop:
  profilable "clock"   // <- the app name porta uses for this container
```

- [ ] **Step 2: Build the example image to confirm it links**

Run: `cd ~/workspaceToit/nodus && jag toit compile -s -o /tmp/b.snapshot examples/clock/clock.toit && jag toit tool snapshot-to-image -m32 --format=binary -o /tmp/b.bin /tmp/b.snapshot`
Expected: exit 0 (the shim compiles into a real app image).

- [ ] **Step 3: On-device smoke (manual — requires a flashed node + running porta)** — document the steps, do not automate:
  1. Flash a node with the new supervisor (`nodus flash …`) and run the `clock` example on it via porta (`porta run …`).
  2. From porta: `porta profile start <node> clock --label smoke --duration-s 5`.
  3. Within ~1-2 poll cycles, confirm node serial shows `supervisor: profile start clock`, then `supervisor: shipped profile result for clock (<N> B)`.
  4. On porta: `porta profile poll <node>` (or the web Profiles panel) shows a result row; `porta profile get <node> <seq>` returns a non-empty blob; the `nodus://profile?node=&seq=` decode link is present.
  5. Send `porta profile start <node> <app-without-shim>` and confirm the node logs the arm but no result ships — porta's session shows "armed — awaiting node" then (after duration_s + grace past the node's next report) "stale / timed-out — no result" once the porta-side coordination change lands.

- [ ] **Step 4: Commit**

```bash
cd ~/workspaceToit/nodus
git add examples/
git commit -m "docs(profiling): wire profilable into the clock example"
```

---

## Notes for the implementer

- **Why the goal lives in heap, not NVS/RAM-bucket:** the remoting process (where the providers live) is re-`spawn`ed every wake and dies on deep-sleep. So an armed deep-sleep node naturally profiles exactly one wake and forgets — porta's command queue (delivers each command once) plus the ephemeral heap give one-shot semantics with no persistence, no clear-on-ship, no run-id table.
- **`run_id` matters only for the run-loop watcher** (to distinguish a fresh arm from a still-standing goal). Deep-sleep never re-reads, so it does not need it.
- **Do not** add `profile` to `apply-to-goal` in `node_command.toit` — `profile` is not an app-set verb; it is dispatched separately in the supervisor (Task 6).
- **porta-side** (`duration_s` column + report-anchored lazy-timeout status) is NOT in this plan — it is the coordination ask in `docs/specs/porta-coordination-profile-timeout.md`, implemented in the porta repo.
