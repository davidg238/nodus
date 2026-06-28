# Design: profile verb — node side (nodus)

Status: approved 2026-06-28 (brainstormed with David). porta side is **done**
(`profile` command verb, `profile_session`/`profile_result` store, `profile?id=`
WRQ ingest, CLI/web/API — see porta `docs/superpowers/specs/2026-06-26-profile-verb-design.md`).
This spec is the **node-side** half: how a nodus node honours `profile start`/`stop`,
runs the Toit profiler inside the *app* container, and ships the encoded result back.

Companion: `docs/specs/porta-coordination-profile-timeout.md` (the one cross-repo ask —
`duration_s` on `profile_session` + a derived lazy-timeout status; no new wire field).

## Why

porta can already arm a remote profile and ingest a result blob, but **no node
honours the verb today**. At `src/supervisor.toit:257-259` the command dispatch's
catch-all calls `apply-to-goal` then prints `"applied $verb"`; `apply-to-goal`
(`src/node_command.toit:47-58`) knows only `run`/`stop` and has **no final `else`**.
So `profile` is a **silent no-op mislabelled "applied"** — porta never learns, and
its `profile_session` stays armed forever. This spec closes that, honestly.

## Locked decisions (brainstorm)

1. **Scope = full profiler**, delivered via **cooperative app opt-in** (a shim the
   app links). Eyes open: nodus runs each app as a *separate container*
   (`containers.start id args`, no profile flag), so the supervisor **cannot
   transparently profile another app's process**. The Toit `Profiler` is
   **per-process** — it profiles tasks in the *calling* process — so the app must
   run it itself. There is no way around this without a profile-aware container spawn.
2. **"App not profilable" = honest log + lazy porta-side timeout.** No descriptor
   capability flag, no nack channel, no new wire field. An app that doesn't link the
   shim simply never polls, never profiles, never submits — and porta derives a
   *"stale / timed-out — no result"* status from `duration_s + grace`. The capability
   flag is deferred as a pure enhancement if timeout ambiguity ever annoys operators.
3. **`register-profilable` RPC dropped.** The shim *polling the goal* is the implicit
   registration; if nothing polls, nothing profiles.

## Wire contract (fixed — porta side, do not change)

The node drains a `profile` command from the `commands?id=` queue. From porta
`internal/command/command.go:172` (`Profile`):

- **start:** `{"verb":"profile","name":"<app>","action":"start","duration_s":<int>[,"continuous":true]}`
- **stop:**  `{"verb":"profile","name":"<app>","action":"stop"}`
- The operator **label is porta-side only** — never on the wire.
- `duration_s` / `continuous` ride only on `start`.

The **result** travels back as a TFTP **WRQ to `profile?id=<mac>`** carrying the
**raw `Profiler.encode` bytes verbatim**. porta correlates the blob to the node's
currently-armed `profile_session` and assigns the per-node `seq`. **No `run_id` on
the wire** — correlation is porta-side by armed session.

Net node-side additions: recognise the verb, carry the intent into the app, run the
profiler in the app, ship the bytes. **Zero new wire fields.**

## The Toit profiler (SDK `core/utils.toit`, class `Profiler`)

All static, all per-process:

- `Profiler.install profile-all-tasks/bool` — install (pass `true` to profile all tasks).
- `Profiler.start` / `Profiler.stop`.
- `Profiler.encode title/string cutoff/int -> ByteArray` — **returns** the encoded
  profile. This is the path we use (not `report`, which calls `send-trace-message` and
  would land in `TraceServiceProvider.handle-trace` tagged `kind:"panic"` — a collision).
- `Profiler.uninstall`.
- `Profiler.do [block]` — convenience wrapper around start/stop.

## Components

### (a) `ProfileControlService` — supervisor-hosted (sibling of `ControlService`)

Mirrors `src/control_service.toit` (selector + client + provider, spawned in
`spawn-remoting_`). The app is a **client** and polls its goal:

```toit
interface ProfileControlService:
  static SELECTOR ::= services.ServiceSelector --uuid="<fresh-uuid>" --major=1 --minor=0
  /** The armed profile goal for $app, or null when disarmed. */
  goal app/string -> Map?       // null | {"action","duration_s","continuous","run_id"}
  static GOAL-INDEX ::= 0
```

- The supervisor's `profile` dispatch arm **sets** this goal on `start` and **clears**
  it on `stop`, last-write-wins per app (mirroring porta's `profile_session`).
- `run_id` is a **node-internal monotonic counter** (NOT from the wire) — used for
  honest logging and to suppress double-submit of the same run.
- Like `ControlServiceProvider`, the provider reads its state through a lambda/handle
  the supervisor owns, so a goal set during command drain is visible to the next poll.

### (b) `ProfileResultService` — supervisor-hosted (sibling)

The app is a **client** and submits its encoded blob:

```toit
interface ProfileResultService:
  static SELECTOR ::= services.ServiceSelector --uuid="<fresh-uuid>" --major=1 --minor=0
  /** Hands the supervisor app $app's encoded profile $blob for northbound delivery. */
  submit app/string blob/ByteArray -> none
  static SUBMIT-INDEX ::= 0
```

- The supervisor buffers the blob and ships it as a WRQ to `profile?id=<mac>` on its
  own gateway-exchange path (same transport the report/telemetry WRQs use).
- **Deliberately separate from `TraceServiceProvider`**, which tags every trace
  `kind:"panic"`. The profile blob must travel its own path so it reaches
  `profile?id=` and not the panic stream.

### (c) App-side opt-in shim — `nodus.profiling`

The app links one line:

```toit
import nodus.profiling show profilable
main: profilable "app"   // "app" = the app's name (matches the wire `name`)
```

**`duration_s` is a *maximum* window cap, not a fill-to target.** The shim profiles
for *at most* `duration_s`, stopping early whenever the natural unit of work ends. There
is no minimum — a short profile is a complete profile.

The shim has **two shapes** keyed by the app's run model; both use the same two services
and the same blob path, differing only in *when* they read the goal and *what* they wrap:

**Run-loop (always-on) app — `profilable name` spawns a background watcher task:**

1. Opens `ProfileControlServiceClient` + `ProfileResultServiceClient`.
2. Polls `goal name` on an interval. When `null` → idle.
3. When armed (non-null goal, unseen `run_id`):
   - `Profiler.install true` → `Profiler.start`.
   - Profile for up to `duration_s` (the main task keeps running), then `Profiler.stop`.
   - `blob = Profiler.encode name cutoff` → `submit name blob`.
   - `Profiler.uninstall`. Record `run_id` as done (suppress re-submit).

**Deep-sleep app — `profilable name` is a *synchronous wrap* of the wake, no polling:**
the app is asleep, so there is no interval to poll. Instead, at **wake start** (right
after the command drain that surfaces the goal), the shim checks `goal name` **once**:

1. If `null` → run the wake's work unprofiled, deep-sleep as normal.
2. If armed (unseen `run_id`):
   - `Profiler.install true` → `Profiler.start` **before** the wake's work.
   - Run the wake's work; `Profiler.stop` when it ends, capped at `duration_s` if the
     wake somehow runs longer. **This profiles exactly one wake** (typically far shorter
     than `duration_s`) — the cap is an upper bound, never a wait.
   - `blob = Profiler.encode name cutoff` → `submit name blob` — queued at the end of the
     wake, **before** deep-sleep. Record `run_id` done.

So an armed deep-sleep node fulfils the profile on its **next wake** and submits a
single-wake blob; it never stays awake to "fill" the window. porta sees the result one
sleep-interval later — handled by the report-anchored timeout (see coordination note).

`cutoff` (per-mille) is a shim constant (default 10, matching `Profiler.report`'s
default) — tunable later, not on the wire.

If a shim arms but its window closes with nothing produced (a guard against the empty
case), it logs honestly and submits nothing — which surfaces as porta's lazy timeout.

## Supervisor dispatch fix (the honesty fix)

In `src/supervisor.toit` command drain, **add an explicit arm before the catch-all**
(currently at lines 257-259):

```toit
else if command.is-profile:
  apply-profile-goal command          // set goal on start / clear on stop, bump run_id
  print "supervisor: profile $(command.action) $(command.name) run=$run_id ..."
else:
  print "supervisor: ignored unknown verb $command.verb"   // was: apply-to-goal + "applied"
```

- The catch-all is corrected from the lying `apply-to-goal … "applied $verb"` to a
  truthful `"ignored unknown verb"` so **all** future unknown verbs stop misreporting.
- `src/node_command.toit` gains `is-profile`, plus `action`/`duration-s`/`continuous`
  accessors mirroring the existing `is-set-mode` / `mode` style.
- The supervisor owns the `ProfileControlService` goal state (a small map keyed by app
  name) and the node-internal `run_id` counter; `apply-profile-goal` mutates it.

## The "not profilable" path (locked)

App without the shim → nobody polls `ProfileControlService.goal` → no blob → porta's
`profile_session` stays armed → **porta** derives a *"stale / timed-out — no result"*
status from `duration_s + grace`. Node side stays honest:

- `profile: armed <app> run=<run_id> dur=<n>s` when the goal flips on.
- `profile: <run_id> produced no result` only if a shim armed but its window closed empty.

**No crash, no descriptor flag, no nack.** An unprofilable app is silent by design.

## porta coordination (the entire cross-repo ask)

See `docs/specs/porta-coordination-profile-timeout.md`. porta adds: `duration_s` on
the `profile_session` row + a **derived** lazy "stale/timed-out — no result" status.
The timeout is **anchored on the node's first report *after* arming** (which proves the
node woke and drained the command), not on `started_at` — otherwise a healthy deep-sleep
node, whose result legitimately arrives one sleep-interval later, would be cried stale.
No background job, no new wire field, no ingest change (the blob already flows through
`profile?id=`).

## Testing (Toit host-mode, per `toit-envelope`)

- **Run-loop shim arms + submits:** fake `ProfileControlService` returns an armed goal →
  watcher installs/starts/encodes → fake `ProfileResultService` captures a **non-empty**
  blob; profile stops at the `duration_s` cap.
- **Deep-sleep shim wraps one wake:** armed goal seen at wake start → shim wraps the
  wake's work, stops when the work ends (well under `duration_s`), submits a non-empty
  blob **before** sleep; a single `run_id` is submitted exactly once.
- **Disarmed:** goal `null` → neither shim submits.
- **Armed-but-empty window:** shim arms, window closes with no work → honest "no result"
  log, no submit.
- **Supervisor dispatch:** a `profile start` command sets the `ProfileControlService`
  goal and **no longer reaches** the catch-all; an unknown verb prints "ignored unknown
  verb" (and does not mutate the app goal set).
- **`node_command` accessors:** `is-profile` / `action` / `duration-s` / `continuous`
  decode the wire args correctly.

## Out of scope

- **Node-side decode tooling** (`nodus profile`, future `nodus-st profile`) — porta
  serves the blob verbatim (base64 over HTTP); decode is a node dev-tool concern,
  documented in porta PROTOCOL §2.10.
- **`continuous` profiling** — the wire carries the flag; the shim reads it but the
  first cut treats it as a single-window run. Repeated re-arming is a follow-up.
- **`is-profiling-supported` descriptor capability** — deferred enhancement (decision 2).
