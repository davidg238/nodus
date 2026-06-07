# chatty

Telemetry up-path test payload. Emits every scalar telemetry type (bool / string / int /
float) plus a log line, so the gateway monitor shows the full typed surface end to end.
Prints `chatty: done` and returns.

- **Entrypoint:** `chatty.toit`
- **Lifecycle:** runs to completion — `run-once` (boot trigger).
- **Dependencies:** `nodus` only (`telemetry_service`).
- **Hardware:** none.

```bash
nodus run examples/chatty/chatty.toit -d <node> --lifecycle run-once --trigger boot -v
```
