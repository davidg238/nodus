# nodus architecture

This is an orientation map for the **node library** in `src/` — the L1 supervisor ("the
keeper") plus the node-side services. The keeper polls a porta gateway, installs delivered
container images, runs them per their declared lifecycle, and either deep-sleeps or runs an
always-on supervised loop.

The gateway owns the wire protocol; see [§4](#4-relationship-to-the-porta-gateway).

## 1. The keeper lifecycle

The design is **linear, not a callback loop**: `main` (`src/supervisor.toit:92`) runs once
per wake. In deep-sleep mode the "loop" *is* the reboot — `esp32.deep-sleep` ends the wake
and the chip re-enters `main` on the next wake. In always-on mode there is a real
in-process loop that never returns.

### Common boot path (both modes)

1. **Wake / boot** — print wake cause; derive the node id from the base MAC (`mac-to-id`, `node_id.toit`).
2. **Open NVS** bucket `"porta"`; load inventory (self-healing stale entries) and the poll interval.
3. **Resolve gateway config (strict)** — `read-gateway-config` (`supervisor.toit:159`) reads `firmware.config["porta"]`. **If unprovisioned, the node deep-sleeps immediately and never polls** — there is no fallback address.
4. **RTC schedule store** — count this wake; read `last-poll-us` from RTC memory (survives deep-sleep, not cold boot).
5. **Spawn the remoting process** (`spawn-remoting_`, `supervisor.toit:451`) — registers the telemetry, trace, and control service providers in a separate process that outlives the wake.
6. **Decide to poll** — poll on cold boot (empty inventory) or once `poll-interval-s` has elapsed. The poll is wrapped in `catch --trace` so a transient failure never strands the node awake.

The poll itself is `poll-and-reconcile` (`supervisor.toit:184`):

7. **Connect (UDP/TFTP)** — `WifiTransport.connect` opens a `TFTPClient` (`transport.toit`).
8. **Drain the command queue** — repeatedly `fetch-bytes "commands?id="`; each returns the oldest undelivered command (or empty when exhausted). Dispatch by verb: `reboot` (deferred), `set-mode`/`set-console`/`set-name` (→ NVS), `set` (→ config blob), `run`/`stop` (→ goal map via `apply-to-goal`).
9. **Reconcile inventory** — build a `GoalState`; `inventory.reconcile goal` yields `to-fetch`/`to-remove`. Fetch streams `payload?id=...` through `ImageStreamWriter` (verifies size+CRC32) into `ContainerImageInstaller` (commits `--run-boot=false`); removals `containers.uninstall`. Persist inventory.
10. **Report (PUT)** — read `esp32.reset-reason`, resolve the reset category (`reset-for-report`), compute the effective check-in cadence (for the `node_config` echo), `build-report`, and `client.put "report?id="`.
11. **Apply deferred reboot** — if a `reboot` was queued, persist the `reboot_commanded` marker, then `esp32.deep-sleep REBOOT-DELAY` (250 ms).

### Path A — deep-sleep duty-cycle (default)

12. `start-installed` (`supervisor.toit:278`) starts all apps; `arm-wakeups` re-arms ext1 GPIO wake pins from triggers.
13. Wait on run-once container handles under `with-timeout max_awake_s` (default 20 s), or sleep `min_awake_s` (default 5 s) if none.
14. `flush-telemetry_` if console-forward is on.
15. `esp32.deep-sleep` for `poll-interval-s`. **Wake re-enters `main` — this is the loop.**

### Path B — always-on (run-loop)

When NVS `mode == "always-on"`, `main` calls `run-always-on` (`supervisor.toit:312`),
which never returns:

12. **HW watchdog** — `esp32.watchdog-init --ms=WD-TIMEOUT-MS` (a *derived* timeout: sum of per-step caps + margin; fed once per loop).
13. **Hold the link** — `net.open` once for the loop's lifetime (per-window `TFTPClient.open/close` only adjusts the refcount; no WiFi re-association).
14. **Install the watchdog provider in this process**; **start + `wd.track`** all run-loop ("managed") payloads (`start-installed-managed`, `supervisor.toit:294`).
15. **The loop**, one window per `LOOP-SLEEP` (60 s):
    - `esp32.watchdog-reset` (feed HW watchdog)
    - `poll-and-reconcile` under `with-timeout POLL-CAP`
    - `reconcile-managed_` (`supervisor.toit:358`) — converge managed payloads with inventory *this window* (no reboot-to-apply gap): stop+untrack removed, hot-start+track newly-installed, hot-swap payloads whose image id changed (stop stale → start new with fresh budget → uninstall old)
    - `sweep-watchdog` (`supervisor.toit:416`) — restart overdue managed payloads (bounded by the restart cap), announce newly-abandoned ones once; forward causes via `log-watchdog-event_`
    - `flush-telemetry_` if console-forward is on
    - `sleep LOOP-SLEEP`

### Two axes: container lifecycle vs node power-mode

`nodus run` carries two settings that are easy to conflate — both bound "how long
things run" — but they sit at different scopes and travel by different mechanisms:

- **`--lifecycle` (`run-once` | `run-loop`) — per *container*.** A property of the deployed app, baked into the image spec (`deploy.ContainerSpec.Lifecycle`) and recorded in inventory as the Artemis-compatible `lifecycle` field; containers on one node may differ. `run-once` = start, complete the one job, done. `run-loop` = a daemon the supervisor keeps alive (`wd.track` + `sweep-watchdog` restart).
- **Power mode (`deep-sleep` | `always-on`) — per *node*.** A property of the whole board, held in NVS as `mode` and set by the atomic `set-mode` command (the `nodus mode` CLI verb), separate from any deploy. It selects the keeper's duty cycle — Path A vs Path B above.

They are orthogonal but practically coupled, and **nothing enforces the pairing** —
`start-installed` runs every installed app regardless of lifecycle. But a `run-loop`
container is only *kept* running by the **always-on** loop's `reconcile-managed_` +
`sweep-watchdog` (Path B). Under `deep-sleep` the node powers down each cycle, which
kills the container; it is relaunched fresh next wake with no carried state and no
watchdog restart — a 5–20 s slice per duty cycle, not a continuous, supervised daemon.

| Container lifecycle | Node power-mode | Pairing |
|---|---|---|
| `run-once` | `deep-sleep` | ✅ wake → run one-shot → report → sleep (the default duty cycle) |
| `run-loop` | `always-on` | ✅ daemon kept alive + watchdog-restarted by the always-on sweep |
| `run-loop` | `deep-sleep` | ⚠️ starts, but deep-sleep kills it each cycle → relaunched each wake (5–20 s slice), unsupervised, no carried state — not continuous |
| `run-once` | `always-on` | ✅ valid but wasteful — the node stays awake after the task finishes |

Why two flags: lifecycle is per-app (baked into the image you ship, so containers
can differ); power-mode is one node-wide setting, sent only to change the board's
duty cycle.

## 2. Module responsibilities

| Module | Responsibility |
|---|---|
| `supervisor.toit` | The L1 keeper: per-wake lifecycle — boot, resolve gateway, poll, reconcile, install/run containers, report, then deep-sleep or run the always-on supervised loop. |
| `gateway_config.toit` | Resolve the provisioned gateway address (`firmware.config["porta"]` → host/port) into a validated `GatewayConfig`, or null when unprovisioned (strict, no fallback). |
| `node_id.toit` | Format the base MAC as 12 lowercase hex digits — the node's stable primary key for `?id=` requests. |
| `transport.toit` | The `GatewayClient`/`Transport` seam; `WifiTransport` brings up WiFi and wraps the `tftp` package's `TFTPClient` (fetch / fetch-bytes / put). |
| `node_command.toit` | Decode a gateway command (verb + args) from JSON and apply `run`/`stop` to the goal-app map; the device never *encodes* commands. |
| `goal_state.toit` | The desired-state model: `App` + `GoalState` (Artemis-compatible apps map + size/crc), with JSON parse/serialize. |
| `triggers.toit` | Artemis-compatible container triggers (boot/install/interval/gpio-high/low/touch); parse/serialize + the ext1 wake-pin mask. |
| `inventory.toit` | The NVS-persisted record of installed apps; reconcile vs a goal; prune-missing self-heal; the pure managed-to-start/stop/update decisions for the always-on loop. |
| `image_writer.toit` | `ImageStreamWriter`: stream a TFTP image into an `ImageInstaller` with bounded memory; verify length + CRC32 on commit. |
| `flash_image.toit` | `ContainerImageInstaller`: the on-device installer that commits `--run-boot=false` (the supervisor owns starting). |
| `report.toit` | Build the per-wake state-report JSON body PUT to the gateway. |
| `reset_category.toit` | Pure mapping of an esp32 `RESET-*` code onto porta's neutral reset vocabulary, plus the reboot-marker override (`reset-for-report`). |
| `schedule_store.toit` | RTC-backed scheduler state across deep-sleep (last-poll time + wake count, magic-guarded for cold boot); `clock-us`. |
| `config_store.toit` | The per-app config NVS blob `{app:{key:value}}`: pure get/set/copy helpers + load/save. |
| `control_service.toit` | RPC service letting a payload read its own config (`get app key`) live from NVS; client + provider. |
| `telemetry_buffer.toit` | Bounded in-RAM ring of telemetry for one wake; panic-preserving eviction; drain prepends a dropped-count marker. |
| `telemetry_codec.toit` | Encode telemetry entries as JSONL for the `data?id=` WRQ. |
| `telemetry_service.toit` | RPC service for payloads to `log`/`report` metrics and for the supervisor to `drain`. |
| `trace_service.toit` | Capture uncaught payload exceptions (panics) as base64 telemetry; return the message so the trace still prints to serial. |
| `watchdog_registry.toit` | Pure liveness bookkeeping for managed payloads (arm/checkin/expired/newly-abandoned/retrack, restart cap) — clock injected, host-testable. |
| `watchdog_service.toit` | RPC service for payloads to `register`/`checkin`; wraps the registry behind a mutex. |

## 3. Cross-cutting concerns

- **Gateway config (strict, no fallback).** Provisioned at flash time as `firmware.config["porta"]`, not compiled in. Absent → the supervisor refuses to poll and deep-sleeps. There is deliberately no constant fallback address.
- **Watchdog (two layers).** *Software*: managed run-loop payloads `register` a deadline and `checkin`; `sweep-watchdog` restarts overdue ones up to `max-restarts` (default 3), then abandons once. All logic is the pure `WatchdogRegistry`, serialized by a mutex (handler tasks + the loop share it); identity is the caller gid. *Hardware*: `esp32.watchdog-init`/`watchdog-reset` is the whole-process backstop in always-on mode.
- **Telemetry.** The remoting process holds one RAM-only `TelemetryBuffer` (deep-sleep wipes it). Payloads push `log` (→ `kind:"log"`) / `report` (→ `kind:"metric"`). `flush-telemetry_` drains via a self-client, encodes JSONL, and ships `data?id=` — only when console-forward is on, best-effort.
- **Panic / trace.** `TraceServiceProvider` registers as the system trace handler; every uncaught trace is buffered as `kind:"panic"` (base64) and survives buffer eviction. The gateway decodes it; `nodus panic` / `nodus monitor` symbolicate via `jag decode`. Expected gateway-window transients (a `with-timeout` `DEADLINE_EXCEEDED` or TFTP block-retry exhaustion) are NOT traced — they degrade to a `log.warn` + `health.poll_timeouts` increment so they don't flood the gateway as false panics (#16).
- **Reset attribution.** `esp32.reset-reason` is mapped onto porta's neutral vocabulary (all watchdog variants + CPU-lockup → `watchdog`; power-glitch → `brownout`). A gateway-commanded `reboot` deep-sleeps to restart (no SW-reset primitive in this SDK), so the one-shot `reboot_commanded` NVS marker (written before, cleared after the next report) overrides the category to `software`. The raw `reset_code` is carried alongside and deliberately disagrees (category = attribution, code = mechanism).
- **Goal reconciliation.** commands → goal → reconcile → inventory mutations. `node_command` mutates a goal map seeded from `inventory.to-goal-map`; that becomes a `GoalState`; `inventory.reconcile` diffs desired (goal) vs installed (inventory) into to-fetch/to-remove. Inventory is the persisted truth; the goal is the transient per-wake target.
- **NVS persistence.** All node-local state lives in the `"porta"` flash bucket: `inventory`, `max_asleep_s`, `min_awake_s`, `max_awake_s`, `console_forward`, `mode`, `name`, `reboot_commanded`, and the `config` blob. RTC user memory separately holds last-poll + wake count across deep-sleep.

## 4. Relationship to the porta gateway

The **porta gateway owns the wire protocol** — canonically
[`porta/docs/PROTOCOL.md`](https://github.com/davidg238/porta/blob/master/docs/PROTOCOL.md).
porta defines the command vocabulary, the report schema, the reset-category vocabulary, and
the TFTP resource names. nodus *conforms*; it decodes commands but never encodes them, and
is one of several heterogeneous node implementations that all speak this protocol.

Wire interactions (UDP/TFTP via `transport.toit`):

| Resource | Op | Purpose |
|---|---|---|
| `commands?id=<mac>` | RRQ | drain the command queue (one at a time) |
| `payload?id=...&name=...&crc=...` | RRQ | image stream |
| `report?id=<mac>` | WRQ | the per-wake state report |
| `data?id=<mac>` | WRQ | JSONL telemetry |

**A report emits** (`build-report`, `report.toit`):

- `apps` — observed installed apps: `{name: {crc, runlevel, lifecycle, triggers}}`
- `config` — applied per-app config blob
- `health` — `{uptime_us, wakes, reset, reset_code, poll_timeouts}` (`reset` = neutral category; `reset_code` = raw esp32 code, recorded but never interpreted; `poll_timeouts` = cumulative expected gateway-window transients degraded to WARN since boot, always-on only, #16). The effective check-in cadence is no longer in `health`; it lives in the `node_config` echo (`max_asleep_s` for deep-sleep, `loop_sleep_s` for always-on).
- `node_config` — echoed operator-visible node state: `mode`, `name`, cadence knob (`loop_sleep_s` or `max_asleep_s`/`max_awake_s`), and the resolved forwarding policy under `forward` (per-stream `on` bool, log `level` token, optional `every_s`; #15).
- `chip` — `system.architecture`
- `sdk` — `system.vm-sdk-version` (the gateway uses `chip`/`sdk` to guard SDK-matched image deploys)
