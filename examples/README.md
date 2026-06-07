# nodus examples

Each example is its own sub-package with a `path: ../..` dependency on `nodus` (except the
standalone smoke payloads). Deploy with [`nodus run`](../docs/CLI.md#nodus-run-apptoit)
unless a `*.pod.yaml` is present.

| Example | What it shows | Lifecycle | Hardware | Tests |
|---|---|---|---|---|
| [hello](hello/) | TFTP-delivered smoke payload (serial heartbeat) | run-once / loop | none | — |
| [chatty](chatty/) | Telemetry **up-path**: every scalar type + a log line | run-once | none | — |
| [control-demo](control-demo/) | Config **down-path**: read own config, echo it back up | run-once | none | — |
| [oom](oom/) | Fault injection — **panic** path (heap exhaustion) | run-once | none | — |
| [wedge](wedge/) | Fault injection — **watchdog** path (silent payload) | run-loop | none | — |
| [vindriktning](vindriktning/) | Production PM1006 air-quality node (always-on) | run-loop | PM1006 + LED | olympic, window |
| [clock](clock/) | Digital clock — large time + half-size date on TFT, once/min in-place redraw | run-loop | fw_keyboard TFT | 1 suite |
| pid-faceplate | PI control loop + TFT faceplate (fw_keyboard) | run-loop | fw_keyboard TFT + keypad | 5 suites |

> **pid-faceplate** source is **not on `master`** — it lives on the
> `feat/pid-faceplate-example` branch (its own `README.md` documents the OOM limitation on
> non-PSRAM ESP32s). `master` only carries its build artifacts (`pf.bin`).

The HW-free payloads (`hello`, `chatty`, `control-demo`, `oom`, `wedge`) double as the
fault-injection / wire-path test fixtures used in the supervisor's hardware trials.
