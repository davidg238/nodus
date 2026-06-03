# Gateway Config (provisioned gateway address) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the compiled-in `GATEWAY-HOST`/`GATEWAY-PORT` constants in `src/supervisor.toit` with a gateway address read at boot from provisioned firmware config, so one image works against any gateway.

**Architecture:** A new pure module `src/gateway_config.toit` isolates resolution/validation of the nested `porta` firmware-config group (host-testable). `supervisor.toit` reads `firmware.config["porta"]` through a thin on-device reader, resolves it once in `main`, and threads the resulting `GatewayConfig` into the call sites that open the transport (`poll-and-reconcile`, `flush-telemetry_`, `run-always-on`). If unprovisioned, the node logs a clear error and deep-sleeps (strict, no fallback). `host/build-envelope.sh` bakes the nested group as an envelope property at build time.

**Cross-repo contract:** The key shape conforms to porta `docs/specs/2026-06-02-tools-toit-design.md` §7 — `firmware.config["porta"]` is a nested map keyed `gateway.host`/`gateway.port`, what the future `porta flash` writer produces. nodus keeps a strict no-fallback absent-key policy (deliberate divergence from porta §7's constant-fallback; there is no meaningful universal address to fall back to).

**Tech Stack:** Toit (SDK `v2.0.0-alpha.192`), `system.firmware`, host test suites (`expect`), bash envelope tooling.

**Spec:** `docs/specs/2026-06-03-gateway-config-design.md` (approved).

---

## File Structure

- **Create** `src/gateway_config.toit` — pure resolver: keys, `GatewayConfig` class, `resolve-gateway-config`.
- **Create** `tests/gateway_config_test.toit` — host suite for the resolver.
- **Modify** `src/supervisor.toit` — remove the two constants; add firmware reader + null-check/sleep in `main`; thread `gw/GatewayConfig` through transport call sites.
- **Modify** `host/build-envelope.sh` — take `<host> [port]` args; bake them via `property set`.

---

## Task 1: Pure resolver module + host tests

**Files:**
- Create: `src/gateway_config.toit`
- Test: `tests/gateway_config_test.toit`

- [ ] **Step 1: Write the failing test**

Create `tests/gateway_config_test.toit` (matches the repo pattern: `import nodus.<module>`, `expect`). Input is the nested `porta` group (a Map, or null) — exactly what `firmware.config["porta"]` returns:

```toit
import expect show *
import nodus.gateway_config show GatewayConfig resolve-gateway-config DEFAULT-PORT

main:
  // valid host + int port
  gw := resolve-gateway-config {"gateway.host": "192.168.0.175", "gateway.port": 6969}
  expect-not-null gw
  expect-equals "192.168.0.175" gw.host
  expect-equals 6969 gw.port

  // valid host, no port -> DEFAULT-PORT
  gw2 := resolve-gateway-config {"gateway.host": "10.0.0.1"}
  expect-not-null gw2
  expect-equals "10.0.0.1" gw2.host
  expect-equals DEFAULT-PORT gw2.port

  // valid host + non-int port (string) -> DEFAULT-PORT
  gw3 := resolve-gateway-config {"gateway.host": "10.0.0.1", "gateway.port": "6969"}
  expect-not-null gw3
  expect-equals DEFAULT-PORT gw3.port

  // null group -> null
  expect-null (resolve-gateway-config null)
  // empty map (no host) -> null
  expect-null (resolve-gateway-config {:})
  // empty-string host -> null
  expect-null (resolve-gateway-config {"gateway.host": ""})
  // non-string host (int) -> null
  expect-null (resolve-gateway-config {"gateway.host": 123})
  // non-Map input (a string) -> null
  expect-null (resolve-gateway-config "porta")
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/gateway_config_test.toit`
Expected: FAIL — `gateway_config` module not found / unresolved import.

- [ ] **Step 3: Write minimal implementation**

Create `src/gateway_config.toit`:

```toit
// nodus/src/gateway_config.toit — resolves the provisioned gateway address from the
// nested `porta` firmware-config group into a validated GatewayConfig.
//
// Shape conforms to porta docs/specs/2026-06-02-tools-toit-design.md §7:
//   firmware.config["porta"] == { "gateway.host": "<host>", "gateway.port": <port> }

/** Firmware-config group holding the provisioned gateway address (mirrors "wifi"). */
KEY-GROUP ::= "porta"
/** Sub-key within the porta group: gateway host (string, required). */
KEY-HOST ::= "gateway.host"
/** Sub-key within the porta group: gateway port (int, optional). */
KEY-PORT ::= "gateway.port"
/** Default gateway port when the port sub-key is absent or not an int. */
DEFAULT-PORT ::= 6969

/** The resolved gateway address a node polls. */
class GatewayConfig:
  host/string
  port/int
  constructor .host .port

/**
Resolves the nested `porta` firmware-config group into a $GatewayConfig, or null when
  the group is absent / not a Map, or its host sub-key is missing/blank/non-string (the
  node is then unprovisioned). The port falls back to $DEFAULT-PORT when absent or not
  an int.
*/
resolve-gateway-config porta-cfg/any -> GatewayConfig?:
  if porta-cfg is not Map: return null
  host := porta-cfg.get KEY-HOST
  if host is not string or host.is-empty: return null
  port-raw := porta-cfg.get KEY-PORT
  port := port-raw is int ? port-raw : DEFAULT-PORT
  return GatewayConfig host port
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/gateway_config_test.toit`
Expected: PASS (no output / exit 0).

- [ ] **Step 5: Analyze the new module**

Run: `toit analyze src/gateway_config.toit`
Expected: clean (no warnings).

- [ ] **Step 6: Commit**

```bash
git add src/gateway_config.toit tests/gateway_config_test.toit
git commit -m "feat(gateway-config): pure resolver for provisioned gateway address"
```

---

## Task 2: Wire the resolver into the supervisor

**Files:**
- Modify: `src/supervisor.toit`

This task has no host test (the supervisor poll loop is not host-tested); the verification gate is a clean `toit analyze`. Make the edits, then analyze.

- [ ] **Step 1: Remove the constants, add imports**

In `src/supervisor.toit`, delete lines 25-27:

```toit
/** Gateway LAN address. Adjust to the host running `gateway serve`. */
GATEWAY-HOST ::= "192.168.0.176"
GATEWAY-PORT ::= 6969
```

Add to the import block (after the existing `import system.containers` on line 6):

```toit
import system.firmware
```

Add after the last `import .` line (after line 23, `import .watchdog_service show WatchdogServiceProvider`):

```toit
import .gateway_config show GatewayConfig resolve-gateway-config KEY-GROUP
```

- [ ] **Step 2: Add the thin on-device reader**

Add this helper next to the other top-level helpers (e.g. just above `load-inventory`, line 130). It is on-device only — on host or when the firmware service is unavailable the read throws and we treat the node as unprovisioned:

```toit
/**
Reads the provisioned gateway address from the `porta` firmware-config group, or null
  when unprovisioned (group/host absent or blank) or the firmware service is unavailable
  (read throws).
*/
read-gateway-config -> GatewayConfig?:
  catch --trace:
    return resolve-gateway-config firmware.config[KEY-GROUP]
  return null
```

- [ ] **Step 3: Resolve once in `main`, sleep if unprovisioned**

In `main`, insert after `poll-interval-s := bucket.get POLL-INTERVAL-KEY ...` (line 82) and **before** `store := ScheduleStore` (line 83) — i.e. after the poll interval is known (needed for the sleep duration) and before any provider/payload bring-up:

```toit
  gw := read-gateway-config
  if gw == null:
    print "supervisor: gateway address not provisioned (firmware.config[\"$KEY-GROUP\"]) — bake it via build-envelope.sh / porta flash; sleeping for $(poll-interval-s)s"
    esp32.deep-sleep (Duration --s=poll-interval-s)
    return
```

- [ ] **Step 4: Thread `gw` into `poll-and-reconcile`**

Change the call site in `main` (line 96) from:

```toit
      poll-interval-s = poll-and-reconcile bucket inventory id poll-interval-s store
```
to:
```toit
      poll-interval-s = poll-and-reconcile bucket inventory id poll-interval-s store gw
```

Change the signature (line 150) to add the trailing param:

```toit
poll-and-reconcile bucket/storage.Bucket inventory/Inventory id/string poll-interval-s/int store/ScheduleStore gw/GatewayConfig -> int:
```

Change the log line (151) and transport open (152):

```toit
  print "supervisor: polling $gw.host:$gw.port as id=$id"
  client/GatewayClient := (WifiTransport --host=gw.host --port=gw.port).connect
```

- [ ] **Step 5: Thread `gw` into `flush-telemetry_`**

Change the signature (line 322):

```toit
flush-telemetry_ id/string gw/GatewayConfig -> none:
```

Change the transport open inside it (line 333):

```toit
    gw-client := (WifiTransport --host=gw.host --port=gw.port).connect
    try:
      gw-client.put "data?id=$id" body
      print "supervisor: shipped $(entries.size) telemetry entr(ies)"
    finally:
      gw-client.close
```

(Note: the local var was named `gw`; rename it to `gw-client` to avoid shadowing the new `gw/GatewayConfig` param. Update both the `.put` and `.close` references.)

Update its two call sites:
- In `main` (line 125): `if (bucket.get CONSOLE-KEY --if-absent=: false): flush-telemetry_ id gw`
- In `run-always-on` (line 270): `if (bucket.get CONSOLE-KEY --if-absent=: false): flush-telemetry_ id gw`

- [ ] **Step 6: Thread `gw` into `run-always-on`**

Change the call site in `main` (line 101):

```toit
    run-always-on bucket inventory id poll-interval-s store gw
```

Change the signature (line 246):

```toit
run-always-on bucket/storage.Bucket inventory/Inventory id/string poll-interval-s/int store/ScheduleStore gw/GatewayConfig -> none:
```

Change its internal `poll-and-reconcile` call (line 265):

```toit
        poll-interval-s = poll-and-reconcile bucket inventory id poll-interval-s store gw
```

(The `flush-telemetry_ id gw` inside `run-always-on` was already updated in Step 5.)

- [ ] **Step 7: Analyze the supervisor**

Run: `toit analyze src/supervisor.toit`
Expected: clean except the pre-existing `schedule_store` deprecation warning (already present before this task). No new warnings, no unresolved identifiers, no unused `GATEWAY-HOST`/`GATEWAY-PORT`.

- [ ] **Step 8: Run the full host suite (no regressions)**

Run: `for t in tests/*_test.toit; do echo "== $t"; toit "$t" || break; done`
Expected: all suites pass (the new `gateway_config_test` plus the existing ones; none import the supervisor address).

- [ ] **Step 9: Commit**

```bash
git add src/supervisor.toit
git commit -m "feat(gateway-config): read gateway address from firmware config; drop compiled constants"
```

---

## Task 3: `build-envelope.sh` — build-only; provision at flash time

> **HW finding (2026-06-03):** the original plan baked the `porta` property into the
> envelope via `property set`. It persists in the envelope file (`property get` shows it)
> but **`jag flash` drops it** (it overwrites device config with its own wifi/identity),
> so the node boots unprovisioned. The working channel is the firmware tool's
> `--config device.json` at flash time. So `build-envelope.sh` builds the envelope only;
> the address is provisioned at flash, not baked.

**Files:**
- Modify: `host/build-envelope.sh`

- [x] **Step 1: Build the envelope only (no baked address)**

`build-envelope.sh` takes no args; it downloads the base envelope, compiles
`src/supervisor.toit` → `-m32` image, `container install supervisor`, and `show`. No
`property set` of the address.

- [x] **Step 2: Document the `--config` provisioning recipe in the header**

The header shows the device.json shape (`wifi` + `porta` groups) and the flash command
`toit tool firmware -e firmware-esp32.envelope flash --config device.json --port …`,
with the note that `jag flash` drops baked properties.

- [x] **Step 3: Syntax-check the script**

Run: `bash -n host/build-envelope.sh` → valid syntax.

- [x] **Step 4: Commit**

```bash
git add host/build-envelope.sh
git commit -m "feat(gateway-config): build-only envelope; provision gateway at flash via --config"
```

---

## Task 4: On-device end-to-end verification — ✅ DONE (2026-06-03)

> Verified on node `30aea41a6208` with the porta gateway on this box's `.175`.

- [x] **Step 1: Build the envelope**

`bash host/build-envelope.sh` → built `firmware-esp32.envelope` with the `supervisor`
boot container, no `jaguar`, SDK `v2.0.0-alpha.192`.

- [x] **Step 2: Provision + flash via `--config`, confirm the node polls `.175`**

`device.json` = `{ "wifi": {wifi.ssid,wifi.password}, "porta": {gateway.host:
"192.168.0.175", gateway.port: 6969} }`; flashed with
`toit tool firmware -e firmware-esp32.envelope flash --config device.json --port
/dev/ttyUSB0`. Console: `supervisor: polling 192.168.0.175:6969 as id=30aea41a6208`,
WiFi up (`.121`), DNS lookup of `.175`, TFTP socket to `192.168.0.175:6969`, `reported
0 app(s)` — over **both** the deep-sleep first-poll and the always-on loop. ✅

> Finding: a `property set porta` *baked into the envelope* is **dropped by `jag flash`**
> (node boots unprovisioned). Provisioning must use the firmware tool's `--config`
> channel (this is what `nodus flash` C3 automates). Spec §3 / build-envelope.sh updated.

- [x] **Step 3: Confirm the unprovisioned path sleeps**

A prior `jag flash` (which dropped the baked property) left the node unprovisioned:
console printed `supervisor: gateway address not provisioned (firmware.config["porta"])
— … sleeping for 30s` and deep-slept with no poll. Strict-no-fallback confirmed. ✅

- [x] **Step 4: Update memory** — recorded HW-verified + the jag-flash-drops-baked-property finding.

---

## Verification (whole feature)

- `toit tests/gateway_config_test.toit` passes.
- `toit analyze src/supervisor.toit` clean except the pre-existing `schedule_store` deprecation.
- Full host suite (`tests/*_test.toit`) green.
- `bash -n host/build-envelope.sh` clean.
- On-device: a `.175`-baked envelope makes the node poll `.175`; an unprovisioned build either fails the build-arg guard or (with the property removed) logs the provisioning error and deep-sleeps.

## Notes / gotchas

- The spawned remoting process does **not** read the address — telemetry ships from the main process via `flush-telemetry_`, so no cross-process firmware read is needed.
- `read-gateway-config` is deliberately on-device-only; on host it throws and returns null. The host-tested logic lives entirely in the pure `resolve-gateway-config`.
- Watch for the `gw` name collision in `flush-telemetry_`: the existing local transport var was named `gw` — rename it to `gw-client` when the `gw/GatewayConfig` param is added.
