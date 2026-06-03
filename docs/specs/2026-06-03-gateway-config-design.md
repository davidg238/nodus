# nodus — provisioned gateway address (design)

Date: 2026-06-03
Status: implemented + HW-verified (2026-06-03); revised to conform to porta `tools-toit` §7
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
- **Writer = flash-time `--config`, NOT a baked envelope property** (HW-verified
  2026-06-03 — see §3). `jag flash` overwrites the device config with its own
  (`--wifi-*` + jag identity), so a property baked into the envelope via `property set`
  does **not** survive it (the node boots unprovisioned). The working channel is
  `toit tool firmware -e <env> flash --config device.json --port …`, where `device.json`
  carries both the `wifi` and `porta` groups. This is the same channel the future
  `nodus flash` (dev-tool C3) automates from `devsdk/provision`. `build-envelope.sh`
  therefore only builds the envelope (no address baked); provisioning is an operator
  flash step. Changing the gateway = reflash with a new `device.json` (no recompile).

## 3. Mechanism (verified against the pinned SDK)

- `import system.firmware` exposes a global `config /FirmwareConfig`. `FirmwareConfig`
  has `operator [] key/string -> any` returning the config entry or **null** if
  absent (`lib/system/firmware.toit:208-213, 244-246`). `firmware.config["porta"]`
  returns the nested provisioned map (or null), the same way the `"wifi"` group holds
  `wifi.ssid`/`wifi.password`.
- **Provisioning channel (HW-verified 2026-06-03):** flash with `toit tool firmware -e
  <env> flash --config device.json --port …`, where `device.json` carries both groups:
  `{ "wifi": {"wifi.ssid":…,"wifi.password":…}, "porta": {"gateway.host":…,
  "gateway.port":…} }`. The node then reads `firmware.config["porta"]` as a **nested
  map** at runtime — confirmed: it polled the provisioned `.175` over both the
  deep-sleep and always-on code paths.
- **What does NOT work:** baking the property into the envelope (`toit tool firmware
  property set porta '{…}'`) *does* persist in the envelope file (`property get` shows
  it), but `jag flash` overwrites device config with its own `--wifi-*`/identity and
  **drops the baked property** — the node boots and logs "not provisioned", then sleeps.
  So provisioning must go through the firmware tool's `--config` channel, not a baked
  property carried through `jag flash`.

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

Builds the envelope (supervisor boot container) **only** — it bakes no address (a baked
property does not survive `jag flash`; see §3). The gateway address is provisioned at
flash time via the `--config` channel, documented in the script header:

```bash
# build the envelope (no address baked):
bash host/build-envelope.sh

# provision WiFi + gateway together at flash time:
#   device.json: { "wifi":  {"wifi.ssid":…,"wifi.password":…},
#                  "porta": {"gateway.host":"192.168.0.175","gateway.port":6969} }
toit tool firmware -e firmware-esp32.envelope flash \
  --config device.json --port /dev/ttyUSB0
```

(Earlier drafts baked `property set porta '{…}'` in the build; HW testing showed
`jag flash` drops it, so the build no longer bakes an address.)

### 4.4 Cleanup

The uncommitted `.175` working-tree edit to `src/supervisor.toit` was discarded at
the start of implementation — the constant it edited is removed, and the address now
comes from provisioned firmware config.

## 5. Data flow

```
envelope build:  build-envelope.sh           → firmware-esp32.envelope (no address)  [host]
provision+flash: toit tool firmware flash --config device.json
   → writes firmware.config groups: "wifi" + "porta"                               [host→device]
boot:  supervisor.main
   → read-gateway-config → firmware.config["porta"]  (nested Map, or null)
        → resolve-gateway-config → GatewayConfig{host,port}  (or null)            [device]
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

**On-device — VERIFIED 2026-06-03** (node `30aea41a6208`, gateway on `.175`):
- Flashed via `toit tool firmware flash --config device.json` (wifi + porta groups) →
  node printed `supervisor: polling 192.168.0.175:6969`, connected, and reported. Proves
  the provisioned nested group surfaces at runtime as `firmware.config["porta"]` (a map),
  over **both** the deep-sleep first-poll and the always-on loop.
- Unprovisioned (porta group absent) → printed `gateway address not provisioned
  (firmware.config["porta"])` and deep-slept 30s, no poll. Strict-no-fallback confirmed.
- Negative finding: a `property set porta` baked into the envelope is dropped by
  `jag flash` (boots unprovisioned) — provisioning must use the `--config` channel (§3).

## 8. Out of scope

- Over-the-wire `set-gateway` command / NVS storage of the address (provisioned-only
  by decision; revisit if field reconfig-without-reflash is needed).
- Any porta/gateway change (none required — this is node-local).
- Making `jag flash` accept an arbitrary-config flag (upstream tool; not ours).
