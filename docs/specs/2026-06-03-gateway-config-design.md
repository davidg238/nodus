# nodus — provisioned gateway address (design)

Date: 2026-06-03
Status: approved
Branch: `feat/gateway-config` (off master; independent of the open pid branch)

## 1. Goal

Stop hard-coding the porta gateway address in source. Today `src/supervisor.toit`
carries `GATEWAY-HOST ::= "192.168.0.175"` and `GATEWAY-PORT ::= 6969` as compiled
constants, so pointing a node at a different gateway means editing source and
recompiling, and per-deployment overrides live as uncommitted working-tree edits.

Move the gateway address to **provisioned firmware config** — the same config
namespace that holds `wifi.ssid`/`wifi.password` — read at boot via
`system.firmware`. One compiled image then works against any gateway; the address
is baked per-envelope at build time, not edited into source.

This was previously identified as the "Phase-2 / Not in scope" follow-up to the
chip/sdk identity work; this design implements it.

## 2. Locked decisions (from brainstorming)

- **Mechanism: provisioned firmware config**, read at runtime via
  `firmware.config[key]` (the `system.firmware` global; same store as wifi creds).
  Set at envelope-build time with `toit tool firmware property set`. (Rejected:
  over-the-wire `set-gateway` NVS command — more moving parts, a protocol verb, and
  a chicken-and-egg seed problem; rejected for now.)
- **Strict, no compiled fallback.** If the host key is absent, the node cannot poll
  — it logs a clear provisioning error and deep-sleeps (inert but recoverable),
  rather than falling back to a built-in default. Forces explicit provisioning.
- **Two keys.** `porta.gateway.host` (required, string) and `porta.gateway.port`
  (optional, int, default `6969` — the stable protocol port). Clean separation, no
  parsing.
- **Provisioning is build-time only.** `jag flash` exposes no arbitrary-config flag
  (only `--wifi-*`/`--name`), so the address is baked into the envelope via
  `property set`, not set per-device at flash time. Changing the gateway = re-bake
  the property + reflash (no recompile-from-source).

## 3. Mechanism (verified against the pinned SDK)

- `import system.firmware` exposes a global `config /FirmwareConfig`. `FirmwareConfig`
  has `operator [] key/string -> any` returning the config entry or **null** if
  absent (`lib/system/firmware.toit:208-213, 244-246`). This reads the same config
  map as `net.wifi`'s `wifi.ssid`/`wifi.password` keys.
- Envelope-build set: `toit tool firmware -e <env> property set <key> <value>`
  persists an arbitrary key (verified: set `porta.gateway` → `property get` returns
  it). String values are JSON-quoted on the command line (`'"192.168.0.175"'`);
  ints are bare (`6969`).
- **To confirm on-device (implementation-time, could not prove on host):** that a
  baked envelope *property* surfaces through runtime `firmware.config[key]`. The
  wifi keys prove the namespace is read at runtime, but via jag's flash-time write,
  not a baked property. First implementation step verifies this end-to-end.

## 4. Components

### 4.1 `src/gateway_config.toit` (new) — pure, testable

Isolates resolution/validation from firmware-service I/O so the logic is host-tested.

```toit
KEY-HOST ::= "porta.gateway.host"
KEY-PORT ::= "porta.gateway.port"
DEFAULT-PORT ::= 6969

class GatewayConfig:
  host/string
  port/int
  constructor .host .port

/** Resolves raw firmware-config values into a GatewayConfig, or null when the
    host is missing/blank (node is then unprovisioned). Port falls back to
    DEFAULT-PORT when absent or not an int. */
resolve-gateway-config host-raw/any port-raw/any -> GatewayConfig?:
  if host-raw is not string or host-raw.is-empty: return null
  port := port-raw is int ? port-raw : DEFAULT-PORT
  return GatewayConfig host-raw port
```

### 4.2 `src/supervisor.toit`

- **Remove** the `GATEWAY-HOST` and `GATEWAY-PORT` constants (lines 26-27). No
  compiled fallback remains.
- **Imports:** `import system.firmware`, `import .gateway_config show GatewayConfig
  resolve-gateway-config KEY-HOST KEY-PORT`.
- **Thin reader** (on-device only; firmware service unavailable → unprovisioned):

  ```toit
  read-gateway-config -> GatewayConfig?:
    catch --trace:
      return resolve-gateway-config firmware.config[KEY-HOST] firmware.config[KEY-PORT]
    return null
  ```

- **In `main`,** read once early (after `bucket`/`poll-interval-s` are known); if
  `null`, log + deep-sleep, skipping the wake:

  ```toit
  gw := read-gateway-config
  if gw == null:
    print "supervisor: porta.gateway.host not provisioned — bake it with `toit tool firmware property set $KEY-HOST`; sleeping"
    esp32.deep-sleep (Duration --s=poll-interval-s)
    return
  ```

  Placement: after `poll-interval-s` is read (it's needed for the deep-sleep
  duration; ~line 81) and **before** `spawn-remoting_` (~line 86) — so an
  unprovisioned node skips bringing up providers/payloads and just sleeps. This is
  ahead of the power-mode branch, so a misprovisioned node sleeps regardless of
  intended power mode (it can do nothing useful without a gateway).

- **Thread `gw/GatewayConfig`** as one new parameter into:
  - `poll-and-reconcile` — the log line prints `$gw.host:$gw.port`; the transport
    is `(WifiTransport --host=gw.host --port=gw.port).connect`.
  - `flush-telemetry_` — `(WifiTransport --host=gw.host --port=gw.port).connect`.
  - `run-always-on` — forwards `gw` to its internal `poll-and-reconcile` /
    `flush-telemetry_` calls.

  Call sites updated: `main` (deep-sleep path) passes `gw`; `run-always-on` passes
  `gw` onward. The spawned remoting process does **not** use the address (telemetry
  ships from the main process via `flush-telemetry_`), so no cross-process config
  read is needed.

### 4.3 `host/build-envelope.sh`

Take the gateway host as a required arg (+ optional port) and bake both via
`property set`, replacing the old "edit the source constant" workflow:

```bash
HOST="${1:?usage: build-envelope.sh <gateway-host> [port]}"
PORT="${2:-}"
KEY_HOST="porta.gateway.host"
KEY_PORT="porta.gateway.port"
# … after `container install supervisor` …
toit tool firmware -e "$ENV" property set "$KEY_HOST" "\"$HOST\""
[ -n "$PORT" ] && toit tool firmware -e "$ENV" property set "$KEY_PORT" "$PORT"
# show step then confirms the properties alongside the containers
```

Building the test firmware becomes `bash host/build-envelope.sh 192.168.0.175`.

### 4.4 Cleanup

The uncommitted `.175` working-tree edit to `src/supervisor.toit` is discarded at
the start of implementation — the constant it edits is being removed, and the
address now comes from the baked property.

## 5. Data flow

```
envelope build:  build-envelope.sh <host> [port]
   → toit tool firmware property set porta.gateway.host "<host>" (+ .port)   [host]
boot:  supervisor.main
   → read-gateway-config → firmware.config[porta.gateway.host/.port]
        → resolve-gateway-config → GatewayConfig{host,port}  (or null)       [device]
   → if null: log "not provisioned" + deep-sleep
   → else: poll-and-reconcile / flush-telemetry_ open WifiTransport host:port
```

## 6. Error handling / edge cases

- **Host key absent / blank / non-string** → `resolve` returns null → log + deep-sleep.
- **Port key absent / non-int** → defaults to `DEFAULT-PORT` (6969).
- **Firmware service unavailable / read throws** → `read-gateway-config` catches and
  returns null (treated as unprovisioned).
- **Host tests** are unaffected: the supervisor poll loop isn't host-tested, and the
  modules that are (telemetry_buffer, trace_service, etc.) don't touch the address.
  Importing `system.firmware` compiles/analyzes clean on host.

## 7. Testing

`tests/gateway_config_test.toit` (host, TDD) on the pure resolver:
- valid host string + int port → `GatewayConfig(host, port)`.
- valid host + null port → `GatewayConfig(host, DEFAULT-PORT)`.
- valid host + non-int port (e.g. a string) → `DEFAULT-PORT`.
- null host → null; empty-string host → null; non-string host (e.g. int) → null.

`toit analyze src/supervisor.toit` must stay clean (only the pre-existing
`schedule_store` deprecation warning).

**On-device (implementation-time):** bake `porta.gateway.host="192.168.0.175"` via
`build-envelope.sh`, flash, confirm the node polls `.175` (proves baked property →
runtime `firmware.config`); and confirm a no-property build logs the provisioning
error and sleeps.

## 8. Out of scope

- Over-the-wire `set-gateway` command / NVS storage of the address (provisioned-only
  by decision; revisit if field reconfig-without-reflash is needed).
- Any porta/gateway change (none required — this is node-local).
- Making `jag flash` accept an arbitrary-config flag (upstream tool; not ours).
