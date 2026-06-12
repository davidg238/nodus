# Reliability & fault model

How a nodus node survives and reports faults: the watchdogs, restart/abandon policy, reset
attribution, panic capture, and the best-effort telemetry path. This consolidates the
fault-handling story that the [architecture](ARCHITECTURE.md) and
[panic-reporting](PANIC-REPORTING.md) docs touch in passing.

## Principle: a fault must never strand the node

Every risky step is bounded and recoverable. The poll is wrapped in `catch --trace`, each
loop step has a timeout cap, and the worst case is always "deep-sleep and try again next
window." A node should never get stuck awake or wedged.

## Two-layer watchdog

### Software watchdog — per managed payload

Run-loop ("managed") payloads register a liveness deadline and check in (see
[WRITING-PAYLOADS.md](WRITING-PAYLOADS.md)). Each always-on window, the supervisor's
`sweep-watchdog` (`src/supervisor.toit:416`):

- restarts any payload whose check-in is overdue, **up to `max-restarts` (default 3)**;
- after the cap is exhausted, **abandons** it and announces that **exactly once** (a
  `newly-abandoned` flag), so the gateway sees the abandonment without log spam.

All the bookkeeping is the pure, host-tested `WatchdogRegistry`
(`src/watchdog_registry.toit`), serialized by a mutex because handler tasks and the loop task
share it. Identity across the RPC boundary is the caller `gid` — the payload sends no id.

A deliberate image hot-swap is **not** a fault: the swap path starts the new image with a
**fresh** restart budget (it does not consume the restart cap).

### Hardware watchdog — whole-process backstop

In always-on mode the supervisor arms the ESP32 hardware watchdog (`esp32.watchdog-init`)
and feeds it once per loop iteration (`esp32.watchdog-reset`). If the supervisor loop itself
hangs, the chip resets. The budget is **derived**, not a magic number: at boot the supervisor
computes it from the current `loop_sleep_s` via the pure `node_config.watchdog-budget-ms`
helper — the sleep plus every per-step cap plus margin (default `60 s → 165 s`). The settable
`loop_sleep_s` (max `MAX-LOOP-SLEEP-S` = 600 s) bounds the worst case at `600 s → 705 s`; a
`set-mode` change re-derives the budget on the **next reboot** (step 1 / Option A), so a longer
cadence never trips the watchdog. A legitimately slow window never trips it; a true hang does.

## Timing caps (`src/supervisor.toit`)

| Constant | Value | Role |
|---|---|---|
| `DEFAULT-MAX-ASLEEP-S` | 30 s | default deep-sleep cadence (sleep duration) |
| `DEFAULT-MIN-AWAKE-S` | 5 s | default deep-sleep awake floor (NVS `min_awake_s`) |
| `DEFAULT-MAX-AWAKE-S` | 20 s | default deep-sleep awake ceiling (NVS `max_awake_s`) |
| `REBOOT-DELAY` | 250 ms | deep-sleep used to effect a commanded reboot |
| `loop_sleep_s` (NVS) | 60 s default, max 600 s | always-on loop sleep / check-in cadence (`set-mode --sleep`) |
| `POLL-CAP` | 30 s | cap on `poll-and-reconcile` per window |
| `FLUSH-CAP` | 20 s | cap on telemetry flush per window |
| `STOP-CAP` | 10 s | cap on stopping a payload |
| watchdog budget | 165 s @ 60 s (705 s @ 600 s) | hardware watchdog (derived at boot via `watchdog-budget-ms`) |

## Reset attribution

The supervisor reads `esp32.reset-reason` once at report time and maps it onto porta's
**neutral category vocabulary** (`src/reset_category.toit`), so the gateway never interprets
raw ESP32 codes. The raw code is reported separately as `reset_code` (diagnostic only).

| ESP32 reason | Reported `reset` |
|---|---|
| power-on | `power-on` |
| deep-sleep wake | `deep-sleep` |
| software | `software` |
| external | `external` |
| panic | `panic` |
| interrupt / task / other watchdog, **CPU lockup** | `watchdog` |
| brownout, **power-glitch** | `brownout` |
| anything else (SDIO/USB/JTAG/eFuse/…) | `unknown` |

CPU-lockup folds into `watchdog` and power-glitch into `brownout` so real hardware faults land
in porta's fault set; the raw `reset_code` still preserves the exact cause.

**Commanded reboot.** This SDK has no software-reset primitive, so a gateway `reboot` is
effected by a brief deep-sleep — which would otherwise look like a normal duty-cycle wake. A
one-shot `reboot_commanded` NVS marker (written *before* the reboot, read and cleared *after*
the next report lands) makes `reset-for-report` override the category to `software` for exactly
that one report. So `reset` (= attribution) and `reset_code` (= mechanism, deep-sleep) can
deliberately disagree, and the override never sticks.

## Panic capture

`TraceServiceProvider` (`src/trace_service.toit`) registers as the system trace handler, so
**any process's** uncaught exception is captured as a `kind:"panic"` telemetry entry (base64
raw trace) while still printing to serial. The gateway stores it; decode it with
[`nodus panic`](CLI.md) (`jag decode`). See [PANIC-REPORTING.md](PANIC-REPORTING.md) for the
full path. The [`oom`](../examples/oom/) example injects this fault on demand.

Note: the supervisor's own gateway-window catch sites distinguish *expected* transients —
a `with-timeout` deadline (`DEADLINE_EXCEEDED`) or TFTP block-retry exhaustion — from genuine
bugs. Expected transients degrade to a `log.warn` and increment `health.poll_timeouts` (a
cumulative-since-boot counter in the report's `health` block) rather than shipping as
`kind:"panic"`. Genuine uncaught exceptions from any process, including unexpected supervisor
errors, still ship as `kind:"panic"` (#16).

## Telemetry delivery is best-effort

Telemetry lives in a bounded RAM ring (`TelemetryBuffer`) that **deep-sleep wipes**. It is
flushed (`data?id=` WRQ) only when console-forwarding is on, under `FLUSH-CAP`. Under memory
pressure the buffer **evicts oldest non-panic entries first** — panics are preserved — and the
drain prepends a dropped-count marker so loss is visible, not silent. Treat metrics/logs as
best-effort; treat panics as durable-ish (preserved through eviction, though a once-only
abandoned event could still be dropped under extreme pressure).

## Fault-injection examples

| Example | Exercises |
|---|---|
| [`oom`](../examples/oom/) | panic path (heap exhaustion → `kind:"panic"`) |
| [`wedge`](../examples/wedge/) | software watchdog (silent run-loop payload → restart ×3 → abandon) |

A loop hang on real hardware is what the hardware watchdog catches (observed as a
`RESET-TASK-WATCHDOG` → `watchdog` category on the next boot).
