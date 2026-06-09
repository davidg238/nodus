# Writing a node payload

A *payload* is a Toit app that the keeper installs and runs on a node. This guide is for
payload authors — for how the supervisor runs your app, see [ARCHITECTURE.md](ARCHITECTURE.md).

A payload is an ordinary Toit program with a `main`. It talks to the supervisor (running in a
separate process on the same node) over three RPC services. Look at the
[examples](../examples/) as you read — every pattern below is taken from one.

## The three services

Import each by package name and open a client:

```toit
import nodus.telemetry_service show TelemetryServiceClient
import nodus.control_service show ControlServiceClient
import nodus.watchdog_service show WatchdogServiceClient
```

| Service | Client | What a payload calls |
|---|---|---|
| Telemetry | `TelemetryServiceClient` | `log message/string` → a `kind:"log"` row; `report name/string value` → a `kind:"metric"` row (`value` is int / float / bool / string) |
| Control | `ControlServiceClient` | `get app/string key/string -> any` — read your own gateway-pushed config; returns `null` if unset |
| Watchdog | `WatchdogServiceClient` | `register deadline-ms/int -> bool`; `checkin -> none` (run-loop liveness) |

### Opening a client

Construct, then `.open` (inherited from the SDK `ServiceClient`):

```toit
client := TelemetryServiceClient
client.open
```

> ⚠ The bare `.open` **throws `"Cannot find service"`** (after a 100 ms timeout) if the
> supervisor's remoting process isn't registered yet. The supervisor spawns the providers and
> waits 200 ms before starting payloads, so this is normally fine. If you want to degrade
> gracefully instead of throwing, the SDK form `client.open --if-absent=: null` returns null.

Call `client.close` when done (run-once payloads should; run-loop daemons keep them open).

## Run-once vs run-loop

Your code shape must match the lifecycle you deploy with (`--lifecycle`):

- **`run-once`** — `main` does its work and returns. The supervisor waits on it (bounded by
  `max_awake_s`, default 20 s) then deep-sleeps. Use for sample-and-report, config echo, one-shot jobs.
  See [`chatty`](../examples/chatty/) and [`control-demo`](../examples/control-demo/).
- **`run-loop`** — `main` never returns; it runs forever on an **always-on** node. Use for
  continuous sensors/daemons. You **must** participate in the watchdog (below). See
  [`vindriktning`](../examples/vindriktning/) and [`wedge`](../examples/wedge/).

### Up-path (telemetry)

```toit
main:
  client := TelemetryServiceClient
  client.open
  client.report "boot" true          // bool
  client.report "counter" 7          // int
  client.report "load" 1.5           // float
  client.log "hello from my payload"
  client.close
```

### Down-path (config)

Set a value from the gateway, read it on the node:

```toit
// gateway:  porta device set my-app threshold 42 -d <node>
control := ControlServiceClient
control.open
threshold := control.get "my-app" "threshold"   // null if unset — guard it
control.close
```

### Watchdog (required for run-loop)

A run-loop payload registers a liveness deadline, then checks in more often than that
deadline. If it stops checking in, the supervisor restarts it (up to 3 times, then abandons
it — see [RELIABILITY.md](RELIABILITY.md)).

`register` returns **false** until the supervisor has tracked your container (a startup /
restart race) — retry until it returns true:

```toit
wd := WatchdogServiceClient
wd.open
while not (wd.register 200_000): sleep --ms=100   // deadline in ms
// ... then, periodically, well within the deadline:
wd.checkin
```

**Gate your check-in on real work** so the heartbeat reflects actual liveness, not just a
timer. `vindriktning` checks in only when a sensor frame arrived since the last check-in:

```toit
frame-since-checkin := false
task::                          // reader task
  while true:
    window.add sensor.air-quality
    frame-since-checkin = true
while true:                     // report task
  sleep REPORT-INTERVAL
  seen := frame-since-checkin
  frame-since-checkin = false
  if seen: wd.checkin           // only ping when the sensor is producing
  // ... build + report the metric ...
```

## Packaging & deploying

- Give the payload its own sub-package with a `package.yaml` that depends on nodus via
  `path: ../..` (the standalone smoke payloads `hello`/`oom` skip this — they import nothing).
- Deploy with [`nodus run`](CLI.md#nodus-run-apptoit):
  ```bash
  nodus run path/to/app.toit -d <node> --lifecycle run-loop --trigger boot
  ```
- Or declare it in a pod spec and use the MCP `pod_deploy` tool — see
  [`../tool/README.md`](../tool/README.md) and [`vindriktning/vin.pod.yaml`](../examples/vindriktning/vin.pod.yaml).

## Testing

Keep the logic that doesn't touch hardware or RPC in **pure functions/classes** and test them
host-side, the way `vindriktning` factors out [`olympic.toit`](../examples/vindriktning/) and
[`window.toit`](../examples/vindriktning/) with `olympic_test.toit` / `window_test.toit`:

```bash
toit examples/vindriktning/olympic_test.toit
```

The sensor/UART/RPC parts are exercised on real hardware; the pure parts are the host-tested
core. See [CONTRIBUTING.md](CONTRIBUTING.md) for the test discipline.
