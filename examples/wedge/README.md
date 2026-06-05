# wedge

Fault-injection payload for the **watchdog** path (the run-loop analog of `oom`). Registers
a short liveness deadline with `WatchdogService` (`CHECKIN-DEADLINE-MS = 15_000`, under the
60 s loop sweep), then deliberately goes silent — simulating a payload whose reader task
died but whose process is still up. The supervisor's `sweep-watchdog` detects the missed
check-in and restarts the container up to the registry's cap (default 3), then abandons it.
Restart banners ship as telemetry (with console on) so the cadence is observable.

- **Entrypoint:** `wedge.toit`
- **Lifecycle:** `run-loop --trigger boot` (requires an always-on node).
- **Dependencies:** `nodus` only (`telemetry_service`, `watchdog_service`).
- **Hardware:** none.

```bash
nodus run examples/wedge/wedge.toit -d <node> --lifecycle run-loop --trigger boot
```
