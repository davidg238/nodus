# oom

Fault-injection payload for the **panic** path. Allocates ~64 KB blocks until the process
heap is exhausted and the runtime throws `ALLOCATION_FAILED`. Because the payload runs in
its own process, the supervisor's `TraceServiceProvider` still forwards the trace as a
`kind:"panic"` telemetry entry, which `nodus monitor` / `nodus panic` symbolicate via
`jag decode`.

- **Entrypoint:** `oom.toit`
- **Lifecycle:** `run-once --trigger boot` (it crashes rather than returning).
- **Dependencies:** none — compiled standalone (no `package.yaml`).
- **Hardware:** none.

```bash
nodus run examples/oom/oom.toit -d <node> --lifecycle run-once --trigger boot -v
nodus panic show -d <node>
```

See [`../../docs/PANIC-REPORTING.md`](../../docs/PANIC-REPORTING.md).
