# control-demo

Config down-path demo. Reads its own config key `target` via `ControlService` and echoes
the typed value back up via `TelemetryService`, so a gateway-pushed config value is
observable end to end in the monitor. Prints `control-demo: done` and returns.

- **Entrypoint:** `control_demo.toit`
- **Lifecycle:** runs once — `run-once` (boot trigger).
- **Dependencies:** `nodus` only (`control_service`, `telemetry_service`).
- **Hardware:** none (the "hardware" is the config down-path flow).

Set the value, then deploy:

```bash
porta device set -d <node> control-demo target=42
nodus run examples/control-demo/control_demo.toit -d <node> --lifecycle run-once --trigger boot -v
```
