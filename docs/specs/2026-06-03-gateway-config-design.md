# nodus — provisioned gateway address (design)

Date: 2026-06-03
Status: approved (revised 2026-06-03 to conform to porta `tools-toit` §7)
Branch: `feat/gateway-config` (off master; independent of the open pid branch)

> **Revision note:** Aligned with the canonical cross-repo contract in porta
> `docs/specs/2026-06-02-tools-toit-design.md` §7. Changed from flat keys
> (`porta.gateway.host`) to the **nested `firmware.config["porta"]` group** keyed
> `gateway.host`/`gateway.port` (what the future `porta flash` writer produces).
> Kept nodus's **strict, no-fallback** absent-key policy (a deliberate divergence from
> porta §7's compiled-constant fallback — there is no meaningful universal address to
> fall back to). See §2.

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

## 2. Locked decisions (from brainstorming + cross-repo alignment)

- **Mechanism: provisioned firmware config**, read at runtime via
  `firmware.config[key]` (the `system.firmware` global; same store as wifi creds).
  (Rejected: over-the-wire `set-gateway` NVS command — more moving parts, a protocol
  verb, and a chicken-and-egg seed problem; rejected for now.)
- **Nested `"porta"` group, conforming to porta.** The canonical cross-repo contract
  is defined in the **porta** repo's `docs/specs/2026-06-02-tools-toit-design.md` §7:
  `porta flash` (Phase 2) will inject `firmware.config["porta"]` as a nested map keyed
  `gateway.host` / `gateway.port`, mirroring how the `"wifi"` group nests
  (`{ "porta": { "gateway.host": "192.168.0.175", "gateway.port": 6969 } }`). The node
  reads `firmware.config["porta"]` (a Map, or null) and indexes `gateway.host` /
  `gateway.port`. nodus conforms to this shape so the future `porta flash` writer
  interoperates without change. (Supersedes the earlier flat-key
  `porta.gateway.host` design.)
- **Strict, no compiled fallback** — a **deliberate divergence** from porta §7, which
  proposes falling back to a compiled `GATEWAY-HOST` constant. There is no meaningful
  universal address to fall back to (the only candidate is some dev's LAN gateway —
  exactly the hardcoded value being removed), so nodus instead logs a clear
  provisioning error and deep-sleeps (inert but recoverable). This is node-local boot
  policy (porta owns the wire protocol, not the node's boot behaviour). The "keep
  `jag run` dev flow" rationale behind porta's fallback does not apply: the supervisor
  ships via `build-envelope.sh` + flash (which provisions the key), not `jag run`;
  payload apps that *are* `jag run` don't read the gateway address.
- **Two sub-keys.** `gateway.host` (required, string) and `gateway.port` (optional,
  int, default `6969` — the stable protocol port).
- **Writer.** Today nothing writes the key (`porta flash` is Phase-2 design only; only
  porta's Phase-1 `porta run` + chip/sdk identity has shipped). nodus's
  `build-envelope.sh` bakes the same nested group at envelope-build time so the node is
  testable now; `porta flash --config device.json` becomes the production writer later
  (same `firmware.config` store either way). `jag flash` exposes no arbitrary-config
  flag (only `--wifi-*`/`--name`), so per-device flash-time provisioning waits on
  `porta flash`. Changing the gateway = re-bake + reflash (no recompile-from-source).

## 3. Mechanism (verified against the pinned SDK)

- `import system.firmware` exposes a global `config /FirmwareConfig`. `FirmwareConfig`
  has `operator [] key/string -> any` returning the config entry or **null** if
  absent (`lib/system/firmware.toit:208-213, 244-246`). `firmware.config["porta"]`
  returns the nested provisioned map (or null), the same way the `"wifi"` group holds
  `wifi.ssid`/`wifi.password`.
- Envelope-build set (nodus path, now): `toit tool firmware -e <env> property set
  porta '{"gateway.host":"<host>","gateway.port":<port>}'` bakes the nested map as the
  `porta` config entry. (Production path, later: `porta flash --config device.json`
  via the same `--config` channel wifi uses.)
- **To confirm on-device (implementation-time):** (1) that a baked envelope *property*
  surfaces through runtime `firmware.config["porta"]`, and (2) that it surfaces as the
  *nested map* (vs flattened). porta §7 asserts "envelope properties == runtime
  `firmware.config`, round-trip verified" for the wifi group via `flash --config`; the
  build-time `property set` of an *object* value is the genuinely unproven bit. If
  `property set` won't take an object, fall back to baking via `flash --config
  device.json` (what porta will use). First on-device step verifies this end-to-end.

## 4. Components

### 4.1 `src/gateway_config.toit` (new) — pure, testable

Isolates resolution/validation from firmware-service I/O so the logic is host-tested.
Takes the whole nested `porta` group value (a Map, or null) — exactly what
`firmware.config["porta"]` returns — and extracts the sub-keys.

```toit
KEY-GROUP ::= "porta"          // firmware.config group, mirrors "wifi"
KEY-HOST  ::= "gateway.host"   // sub-key within the porta group
KEY-PORT  ::= "gateway.port"
DEFAULT-PORT ::= 6969

class GatewayConfig:
  host/string
  port/int
  constructor .host .port

/** Resolves the nested `porta` firmware-config group into a GatewayConfig, or null
    when the group is absent/not-a-map or its host is missing/blank/non-string (node
    is then unprovisioned). Port falls back to DEFAULT-PORT when absent or not an int. */
resolve-gateway-config porta-cfg/any -> GatewayConfig?:
  if porta-cfg is not Map: return null
  host := porta-cfg.get KEY-HOST
  if host is not string or host.is-empty: return null
  port-raw := porta-cfg.get KEY-PORT
  port := port-raw is int ? port-raw : DEFAULT-PORT
  return GatewayConfig host port
```

### 4.2 `src/supervisor.toit`

- **Remove** the `GATEWAY-HOST` and `GATEWAY-PORT` constants (lines 26-27). No
  compiled fallback remains.
- **Imports:** `import system.firmware`, `import .gateway_config show GatewayConfig
  resolve-gateway-config KEY-GROUP`.
- **Thin reader** (on-device only; firmware service unavailable → unprovisioned):

  ```toit
  read-gateway-config -> GatewayConfig?:
    catch --trace:
      return resolve-gateway-config firmware.config[KEY-GROUP]
    return null
  ```

- **In `main`,** read once early (after `bucket`/`poll-interval-s` are known); if
  `null`, log + deep-sleep, skipping the wake:

  ```toit
  gw := read-gateway-config
  if gw == null:
    print "supervisor: gateway address not provisioned (firmware.config[\"$KEY-GROUP\"]) — bake it via build-envelope.sh / porta flash; sleeping"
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

Take the gateway host as a required arg (+ optional port) and bake the nested `porta`
group via `property set`, replacing the old "edit the source constant" workflow:

```bash
HOST="${1:?usage: build-envelope.sh <gateway-host> [port]}"
PORT="${2:-6969}"
# … after `container install supervisor` …
# Bake firmware.config["porta"] = {"gateway.host": "<host>", "gateway.port": <port>}
toit tool firmware -e "$ENV" property set porta \
  "{\"gateway.host\":\"$HOST\",\"gateway.port\":$PORT}"
# show step then confirms the property alongside the containers
```

Building the test firmware becomes `bash host/build-envelope.sh 192.168.0.175`. (If
`property set` rejects an object value, fall back to baking the same map via the
`flash --config device.json` channel — the path `porta flash` will use.)

### 4.4 Cleanup

The uncommitted `.175` working-tree edit to `src/supervisor.toit` is discarded at
the start of implementation — the constant it edits is being removed, and the
address now comes from the baked property.

## 5. Data flow

```
envelope build:  build-envelope.sh <host> [port]
   → property set porta '{"gateway.host":"<host>","gateway.port":<port>}'      [host]
boot:  supervisor.main
   → read-gateway-config → firmware.config["porta"]  (nested Map, or null)
        → resolve-gateway-config → GatewayConfig{host,port}  (or null)         [device]
   → if null: log "not provisioned" + deep-sleep
   → else: poll-and-reconcile / flush-telemetry_ open WifiTransport host:port
```

## 6. Error handling / edge cases

- **`porta` group absent / not a Map** → `resolve` returns null → log + deep-sleep.
- **`gateway.host` absent / blank / non-string** → `resolve` returns null → sleep.
- **`gateway.port` absent / non-int** → defaults to `DEFAULT-PORT` (6969).
- **Firmware service unavailable / read throws** → `read-gateway-config` catches and
  returns null (treated as unprovisioned).
- **Host tests** are unaffected: the supervisor poll loop isn't host-tested, and the
  modules that are (telemetry_buffer, trace_service, etc.) don't touch the address.
  Importing `system.firmware` compiles/analyzes clean on host.

## 7. Testing

`tests/gateway_config_test.toit` (host, TDD) on the pure resolver (input is the nested
`porta` group map, or null):
- `{ "gateway.host": h, "gateway.port": p }` → `GatewayConfig(h, p)`.
- `{ "gateway.host": h }` (no port) → `GatewayConfig(h, DEFAULT-PORT)`.
- `{ "gateway.host": h, "gateway.port": "6969" }` (non-int port) → `DEFAULT-PORT`.
- `null` group → null; `{}` (no host) → null; empty-string host → null; non-string
  host (e.g. int) → null; non-Map input (e.g. a string) → null.

`toit analyze src/supervisor.toit` must stay clean (only the pre-existing
`schedule_store` deprecation warning).

**On-device (implementation-time):** bake `porta` = `{"gateway.host":"192.168.0.175",
"gateway.port":6969}` via `build-envelope.sh 192.168.0.175`, flash, confirm the node
polls `.175` (proves baked nested property → runtime `firmware.config["porta"]` as a
map); and confirm a build with the property removed logs the provisioning error and
sleeps.

## 8. Out of scope

- Over-the-wire `set-gateway` command / NVS storage of the address (provisioned-only
  by decision; revisit if field reconfig-without-reflash is needed).
- Any porta/gateway change (none required — this is node-local).
- Making `jag flash` accept an arbitrary-config flag (upstream tool; not ours).
