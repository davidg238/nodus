# Design note: Always-on vin (run-loop power mode + WatchdogService)

**Date:** 2026-05-27
**Status:** Decisions captured to implementation depth via `superpowers:brainstorming`;
ready for `writing-plans`. All design sections approved by the user in session.
**Extends:** `2026-05-24-node-lifecycle-reliability-design.md` (closes its always-on /
run-loop open items). Builds directly on the **run-once slice** (already built +
hardware-verified: `lifecycle` field plumbed `goal_state → node_command → InstalledApp →
supervisor`; `supervisor.main` `wait`s on run-once handles under `MAX-AWAKE`).

## Goal

Make vin a genuinely always-on payload. The real PM1006 sensor emits frames in sparse,
bursty groups, so the run-once "8-samples-per-wake" cycle can't reliably complete before
the awake cap. vin's natural home is a continuously-sampling, wall/USB-powered node that
never deep-sleeps. This spec adds the always-on power mode to the supervisor, converts vin
to a `run-loop` daemon, and adds the reliability layer that an always-on node needs.

## Scope

**Scope = "slice + reliability".** In:

- An **always-on power-mode branch** in the supervisor (`main` branches on a persisted
  power mode; default `deep-sleep`, unchanged).
- A **`set-power-mode` command verb** + NVS key (no validation/rejection yet).
- **vin converted to `run-loop`** with a time-windowed periodic report.
- The **reliability layer**: HW watchdog fed each loop iteration, a cross-container
  **WatchdogService** (checkin + auto-restart) guarding run-loop payloads, and
  `with-timeout` on every blocking supervisor call.

**Deferred** (explicitly out of scope, restated so the spec is unambiguous):

- Power-mode **validation / fail-loud rejection** of a run-loop app on a deep-sleep node
  (the "declared + validated" half of the locked power-mode decision).
- Gateway **promotion UX** for power mode.
- **Cap-health / restart-event northbound shape** (restarts are log-level for now).
- **Telemetry-flush-cadence decoupling** for always-on.

## Architecture: the power-mode branch

The supervisor's `main` branches on a **persisted power mode** (NVS key, default
`deep-sleep`):

- **`deep-sleep` (default, unchanged):** today's linear pass — poll → reconcile → start
  run-once payloads → `wait` on them under `MAX-AWAKE` → flush → `esp32.deep-sleep`. Reboot
  is the loop. This path is shipped and hardware-verified; the slice **must not regress it**.
- **`always-on` (new):** never calls `deep-sleep`. Brings the link up once, starts
  installed payloads (the existing `start-installed` already returns only run-once handles,
  so run-loop apps are started and not waited on), then enters the single supervised
  northbound loop below.

Power mode is set by a new **`set-power-mode`** verb in `node_command.toit` (alongside
`set-poll-interval` / `set-console` / `set`), persisted to NVS. **No validation yet:** per
the locked decision, a run-loop app on a deep-sleep node is simply not waited on and is
killed by deep-sleep — a sharp edge we **document** rather than reject. The "validated /
fail-loud" half stays deferred.

## The always-on loop (single supervised task, persistent link)

One task runs the loop. WiFi is brought up **once** at entry and kept associated across
all windows (persistent link — chosen over per-window teardown because the node is
wall/USB-powered, so radio idle power is irrelevant and a reconnect-state-machine per
cycle is pure cost). The HW watchdog is fed once per iteration as the whole-process
backstop.

```
init HW watchdog (--ms = WD-TIMEOUT)         # WD-TIMEOUT derived: > sum of per-step caps + margin
bring link up (persistent)
start installed payloads (run-loop not waited on)
loop forever:
    watchdog-reset                            # feed: proves the loop is live
    with-timeout LINK-CAP:   ensure-link-up   # reconnect-on-failure (no per-cycle teardown)
    with-timeout POLL-CAP:   poll → drain commands → reconcile goal   # W1 intake
    sweep WatchdogService deadlines           # restart any wedged run-loop payload (below)
    with-timeout FLUSH-CAP:  flush telemetry buffer → send report     # W2 egress
    sleep-to-next-window (REPORT-INTERVAL, ~60s)
```

`with-timeout` wraps **every** blocking call so a slow/silent gateway degrades into the
next window instead of wedging — and so the loop cannot block long enough to false-trip
the HW watchdog. `WD-TIMEOUT` is a **derived constant** (≥ the sum of the per-step caps
plus margin), never a magic number, because the ESP32 TWDT watches task liveness and
false-trips if `--ms` is shorter than the longest legitimate blocking window.

## WatchdogService: guarding run-loop payloads

In always-on mode, run-loop payloads are **not** `wait`ed on, and the container primitives
(`Container.wait` / `on-stopped`) only fire on **exit** — they cannot detect a container
that is **wedged but still alive**. The only way to catch that is for the payload to prove
liveness. So the supervisor exposes a southbound checkin service, structurally identical to
`TelemetryService` / `ControlService`.

**Service interface** (`WatchdogService` provided by the supervisor;
`WatchdogServiceClient` used by payloads):

- `register --deadline-ms` — the payload declares its checkin deadline once.
- `checkin` — periodic liveness ping.

**Caller identity is free:** when a payload invokes a service method, the framework passes
the caller's **`gid`** to the handler
(`ServiceHandler.handle … --gid --client`, see `system/containers.toit`). The supervisor
keys its registry on `gid`, so it knows *which* container checked in without the payload
self-identifying.

**Supervisor state:** `gid → { Container handle, image id, deadline-ms, last-checkin,
restart-count }`. The single loop already runs once per window; each iteration it sweeps
the registry. For any payload where `now − last-checkin > deadline-ms`, it escalates:

```
container.stop                 # stop-container + wait for exit code (verified API)
containers.start id            # restart from the same image id → fresh handle
update registry (new handle, last-checkin = now, restart-count++)
log the restart                # northbound restart-event shape is deferred → log-level for now
```

The supervisor already holds the image `id` (it is in `InstalledApp` / goal) and the live
`Container` handle from `start-installed`, so `stop` + `start id` is a verified, clean
restart path (`Container.stop -> int`, `containers.start id -> Container`).

**Two baked-in policies:**

- **Anti-lying-ping.** A heartbeat from an idle, always-running task would keep pinging
  while the work task is dead. So vin checks in **gated on real progress** — it pings only
  if a frame arrived since the last checkin. A bare heartbeat is forbidden by construction.
- **Restart-storm guard.** After `MAX-RESTARTS` consecutive restarts that don't stick, the
  supervisor stops restarting that payload and escalates (log/report), so a chronically
  broken payload can't loop forever.

### Why the supervisor does not use this service for itself

The WatchdogService's deadline sweep **runs inside the supervisor's own loop task**. If the
supervisor registered and checked in to its own service, the checker and the checked would
be the same task: when that task dies or wedges, the sweep stops too, so the missed
self-checkin is never noticed. **A watchdog cannot watch the task that runs it.** That
circularity is exactly why supervisor self-liveness is the **HW watchdog's** job — the
ESP32 TWDT is an independent timer outside the Toit scheduler and keeps counting even when
the whole process wedges. Clean division: **WatchdogService guards payload containers
(other processes); the HW watchdog guards the supervisor itself.**

## Watchdog layering (consolidated)

This supersedes the parent spec's "intra-process SW task-restart wd" as layer 2 — now
redundant, since the supervisor loop is one task that feeds the HW watchdog each iteration,
so a dead/wedged loop is already caught by layer 1.

1. **HW watchdog** — `esp32.watchdog-init/reset/deinit`, fed per loop-iteration. Backstops
   a wedged *or* dead supervisor loop. Whole-chip. `reset-reason == 6 (RESET-TASK-WATCHDOG)`
   is detectable next boot (log-level for now).
2. **WatchdogService (checkin + auto-restart)** — cross-container; guards run-loop payloads.
   *(replaces the old intra-process task-restart wd.)*
3. **`with-timeout`** on every blocking call — graceful degradation; also keeps the loop
   from blocking long enough to false-trip the HW watchdog.
4. **`Container.wait` + cap** — deep-sleep mode's run-once liveness (unchanged).

## vin payload: run-once → run-loop

`examples/vindriktning/vin.toit` becomes a continuous daemon (`main` never returns →
installed with `--lifecycle=run-loop`). Decision: **time-windowed periodic report** (over
tumbling N-sample batches or a raw stream — both rejected; a bounded window is robust to
bursty/sparse framing because it never blocks for exactly N frames).

```
main:
    open PM1006 on UART (rx = gpio 21, tx = gpio 17 dummy), LED on gpio 13 active-low
    window := bounded deque (cap N, drops oldest)
    wd := WatchdogServiceClient; wd.register --deadline-ms=…
    tel := TelemetryServiceClient
    spawn reader task:
        loop:
            frame := sensor.next
            window.add frame.pm25
            led-pulse 40ms
            note "frame arrived since last checkin"
    loop forever:                              # report task
        sleep REPORT-INTERVAL (~60s)
        if a frame arrived since last checkin: wd.checkin   # gated — anti-lying-ping
        if window not empty:
            tel.report "pm25" (olympic-mean window)         # trimmed mean over the window
```

- **Bounded deque** never blocks waiting for exactly N frames; oldest drops when full.
- **Aggregation stays the app's job** (olympic / trimmed mean computed in the payload,
  reusing `examples/vindriktning/olympic.toit`); the supervisor's W2 window just ships
  whatever `tel.report` buffered.
- **Driver verbatim** — the vendored `vindriktning.toit` (tx = `gpio.Pin 17` dummy, *not*
  `--tx=null`), LED feedback on gpio 13, as hardware-verified in the run-once session.
- **N** ≈ 2–3× expected frames-per-interval; **REPORT-INTERVAL** ≈ 60 s (honors the
  original per-minute cadence). Both are named constants in the spec, not magic numbers.

## Error handling

- **Slow/silent gateway** → per-step `with-timeout` expires; the loop logs and proceeds to
  the next window. No wedge, no reset.
- **Dropped link** → `ensure-link-up` re-associates next iteration; if it can't within
  `LINK-CAP`, the window is skipped and retried next cycle (no per-cycle teardown).
- **Supervisor loop dies/wedges** → no HW-watchdog feed → chip resets; `reset-reason == 6`
  logged.
- **Run-loop payload wedges (alive but stuck)** → missed checkin → WatchdogService
  stop+restart; after `MAX-RESTARTS`, escalate and stop restarting.
- **vin sensor goes silent** → window empties; the report task skips reporting that
  interval (guarded by `if window not empty`) rather than reporting stale/zero data. vin
  also withholds its checkin (gated on a frame arriving), so a *truly* dead reader still
  trips the watchdog while a *legitimately quiet* sensor does not falsely report data.
- **Sharp edge (documented, not handled):** run-loop app on a `deep-sleep` node — started,
  not waited on, killed by deep-sleep. Validation deferred.

## Testing

- **Host suites** (`tests/*_test.toit`, run `toit tests/<name>_test.toit`):
  - power-mode NVS round-trip + `set-power-mode` verb encode/decode in `node_command`;
  - bounded-deque windowing + olympic mean over a partial/bursty window;
  - `WD-TIMEOUT` derivation sanity (≥ sum of per-step caps);
  - WatchdogService deadline logic: checkin resets the deadline; a missed deadline triggers
    a restart; `MAX-RESTARTS` halts the restart loop.
- **Hardware verification** (mirrors the run-once session's method — flash the always-on
  supervisor on the test node):
  - it stays awake and runs periodic windows without deep-sleeping;
  - vin reports `pm25` roughly every interval off the real PM1006 despite bursty frames;
  - a forced vin reader-task death → WatchdogService restarts the vin container (log shows
    stop+restart) and reporting resumes;
  - a forced supervisor-loop hang → HW watchdog resets the chip → clean reboot →
    `reset-reason == 6` logged.

## Implementation surface (where the changes land)

- `src/node_command.toit` — new `set-power-mode` verb.
- `src/config_store.toit` (or equivalent NVS store) — power-mode key, default `deep-sleep`.
- `src/supervisor.toit` — branch on power mode; the always-on loop; HW-watchdog
  init/feed/deinit; WatchdogService deadline sweep wired into the loop.
- new `src/watchdog_service.toit` — `WatchdogService` provider + `WatchdogServiceClient`
  (register / checkin), registry keyed on `gid`, stop+restart escalation.
- `examples/vindriktning/vin.toit` — run-loop conversion (bounded deque, reader/report
  tasks, gated checkin).
- `examples/vindriktning/package.yaml` — depend on the watchdog client (already deps nodus).

## Decision log

1. **Scope = slice + reliability** (vs minimal / full). Deferred items listed under Scope.
2. **Power mode = explicit, declared, not validated** — `set-power-mode` verb + NVS key,
   default `deep-sleep`; no run-loop-on-deep-sleep rejection yet.
3. **vin run-loop model = time-windowed periodic report** (bounded deque + olympic mean
   every ~60 s) — over tumbling N-batches / raw stream.
4. **Concurrency = single supervised northbound task** (vs separate poll+flush tasks /
   HW-only). Least mutex surface; HW wd fed each iteration.
5. **Link lifecycle = persistent** (Approach A, vs per-window teardown / keep-alive probe)
   — node is wall-powered; reconnect-on-failure inside the one loop.
6. **WatchdogService = full checkin + auto-restart** (vs checkin-only / defer) — verified
   `Container.stop` + `containers.start id` restart path; `gid` is the identity key;
   anti-lying-ping (gated checkin) + restart-storm guard (`MAX-RESTARTS`).
7. **Supervisor self-liveness = HW watchdog, not WatchdogService** — a watchdog cannot
   watch the task that runs it; consolidates the parent spec's intra-process SW
   task-restart wd into layer 1.
