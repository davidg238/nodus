# nodus examples

Each example is its own sub-package with a `path: ../..` dependency on `nodus` (except the
standalone smoke payloads). Deploy with [`nodus run`](../docs/CLI.md#nodus-run-apptoit)
unless a `*.pod.yaml` is present.

| Example | What it shows | Lifecycle | Hardware | Tests |
|---|---|---|---|---|
| [hello](hello/) | TFTP-delivered smoke payload (serial heartbeat) | run-once / loop | none | — |
| [chatty](chatty/) | Telemetry **up-path**: every scalar type + a log line | run-once | none | — |
| [oom](oom/) | Fault injection — **panic** path (heap exhaustion) | run-once | none | — |
| [wedge](wedge/) | Fault injection — **watchdog** path (silent payload) | run-loop | none | — |
| [vindriktning](vindriktning/) | Production PM1006 air-quality node (always-on) | run-loop | PM1006 + LED | olympic, window |
| [clock](clock/) | Digital clock — large time + half-size date on TFT, once/min in-place redraw | run-loop | fw_keyboard TFT | 1 suite |

> **Not on `master` (untracked / branch-only).** A few examples are kept on disk but
> deliberately excluded from the repo until their hardware story is verified — they are
> gitignored (`examples/control-demo/`, `examples/door/`, `examples/pid-faceplate/`):
> - **control-demo** — config **down-path** demo (read own config, echo it back up).
> - **door** — battery reed door sensor, deep-sleep `run-once`; its deep-sleep power
>   story is HW-unverified (GPIO0 strapping/USB auto-reset conflict, no real reed yet).
> - **pid-faceplate** — PI control loop + TFT faceplate; lives on the
>   `feat/pid-faceplate-example` branch and documents an OOM limitation on non-PSRAM ESP32s.

The HW-free payloads (`hello`, `chatty`, `oom`, `wedge`) double as the
fault-injection / wire-path test fixtures used in the supervisor's hardware trials.
