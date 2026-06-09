# vindriktning

The production air-quality node, built on the IKEA VINDRIKTNING / PM1006 particulate
sensor. A reader task fills a bounded most-recent-N window from the (bursty, sparse) PM1006;
every 60 s a report task ships the **olympic (trimmed) mean** of pm25 as telemetry and
checks in to the supervisor watchdog — but only when a frame actually arrived since the last
check-in, so the heartbeat reflects real sensor liveness. This is the "always-on vin"
milestone node.

## Files (note the roles)

| File | Role |
|---|---|
| **`vin.toit`** | **The entrypoint / run-loop daemon.** Has `main`; wires sensor + window + telemetry + watchdog and drives the LED. *This is what gets installed/run* — not `vindriktning.toit`. |
| `vindriktning.toit` | The **PM1006 driver** (vendored verbatim from the upstream `vindriktning` repo). `class Vindriktning` opens a 9600-baud UART, validates 20-byte frames, exposes `air-quality`. A library, no `main`. |
| `olympic.toit` | Pure helper: `olympic-mean` (trimmed mean; needs ≥3 samples). Host-tested. |
| `window.toit` | Pure helper: `class Window`, a bounded most-recent-N buffer. Host-tested. |
| `vin.pod.yaml` | Canonical deploy spec (Artemis pod-specification v1): `entrypoint: vin.toit`, `lifecycle: run-loop`, `triggers: [boot]`, `runlevel: 3`. |

## Details

- **Lifecycle:** `run-loop`, boot trigger, `REPORT-INTERVAL = 60s`. Requires an **always-on** node.
- **Dependencies:** `nodus` (`telemetry_service`, `watchdog_service`) + core `gpio`/`serial`/`uart`. The PM1006 driver is vendored in-tree.
- **Hardware:** **requires real hardware** — a PM1006/VINDRIKTNING sensor on UART RX-PIN 21 and a status LED on LED-PIN 13 (active-low, 40 ms pulse per frame).
- **Tests:** `olympic_test.toit`, `window_test.toit` (host suites for the pure helpers).

## Deploy

Via the pod spec / `pod_deploy` (nodus MCP), or directly:

```bash
nodus run examples/vindriktning/vin.toit -d <node> --lifecycle run-loop --trigger boot
nodus mode always-on -d <node>
porta device set-forward -d <node> --print off --log off --telemetry on   # telemetry forwarding
```
