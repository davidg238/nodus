# Emit `chip` + `sdk` firmware identity in the report (porta /tools/toit companion)

**Status:** ready to implement (2026-06-02). Small, self-contained nodus change.

## Why

porta shipped `/tools/toit` Phase 1 — the `porta run` command (compile a Toit
app, relocate it, deploy via the payload/run path). Its headline guardrail is an
**SDK-version match**: a relocated Toit image only runs on the SDK version it was
built with, so before deploying, porta compares the active build SDK
(`toit version`) against the node's **self-reported** SDK and refuses on mismatch.

The node is the TFTP **client** — the gateway can never query it — so identity is
**pushed, not pulled**: it rides on the `report` the node already PUTs every wake.
The porta side is already done and merged (it stores `chip`/`sdk` on the node row
and reads them in the `porta run` guard). **Until nodus emits these two keys,
`porta run` correctly *blocks* on every node with "hasn't reported its firmware
identity yet."** This task unblocks it.

## The protocol contract (already canonical in porta)

porta's `docs/PROTOCOL.md` §3 now documents two **additive, optional** top-level
report keys (alongside `apps`/`config`/`health`):

| Key | Type | Example | Meaning |
|-----|------|---------|---------|
| `chip` | string (optional) | `"esp32"`, `"esp32c6"`, `"esp32s3"` | Node chip variant. Informational for `porta run`; drives flash-envelope selection in porta Phase 2. |
| `sdk` | string (optional) | `"v2.0.0-alpha.192"` | Toit SDK version the firmware was built with. `porta run` refuses to deploy an image built with a different SDK (overridable with `--force`). |

They are **additive and optional** — a node that omits them still conforms; the
gateway COALESCEs absent/empty values so they never clobber a previously-known
identity. So this change is wire-compatible: no gateway coordination needed beyond
what already shipped.

## The on-device API (ground truth, SDK `^2.0.0-alpha.192`)

Both values come from the **`system`** module (verified in
`<toit-sdk>/lib/system/system.toit`):

```toit
import system

system.vm-sdk-version  // → string, e.g. "v2.0.0-alpha.192"  (system.toit:196)
system.architecture    // → string, e.g. "esp32" / "esp32c6" (system.toit:75)
```

- `system.vm-sdk-version` is the **VM/firmware** SDK version — exactly what porta
  compares against `toit version`. (Do **not** use `app-sdk-version`, which is the
  snapshot's compiler version; we want the firmware's.)
- `system.architecture` returns the chip-variant string directly. The matching
  constants are `ARCHITECTURE-ESP32`/`-ESP32C3`/`-ESP32C6`/`-ESP32S2`/`-ESP32S3`
  (system.toit:60–72). There is **no** separate "chip model" API — `architecture`
  is the authoritative runtime chip identifier. (The `esp32` module only exposes
  `mac-address`, reset/wake reasons, etc. — nothing chip-variant.)

Both are cheap primitive reads; no caching needed.

## The change

**File:** `src/report.toit` — function `build-report` (the only place the report
body is assembled). Add the two top-level keys to the encoded object.

```toit
import system   // add this import
import encoding.json
import .inventory show Inventory InstalledApp

build-report inventory/Inventory --config/Map={:} --uptime-us/int --wakes/int -> ByteArray:
  apps := {:}
  inventory.apps.do: | name/string a/InstalledApp |
    apps[name] = {
      "crc": a.crc,
      "runlevel": a.runlevel,
      "lifecycle": a.lifecycle,
      "triggers": a.triggers.to-map,
    }
  return json.encode {
    "apps": apps,
    "config": config,
    "health": {"uptime_us": uptime-us, "wakes": wakes},
    "chip": system.architecture,
    "sdk": system.vm-sdk-version,
  }
```

That is the whole functional change. `supervisor.toit` (the caller) needs no edit —
it already calls `build-report` each wake.

## Test

**File:** `tests/report_test.toit` — extend the existing host test. Because
`system.architecture` / `system.vm-sdk-version` resolve on the host too (host VM),
assert the keys are present and non-empty strings rather than pinning exact values
(host arch ≠ esp32, and the SDK string moves with the toolchain):

```toit
  obj := json.decode body
  expect (obj.contains "chip")
  expect (obj.contains "sdk")
  expect obj["chip"] is string and obj["chip"].size > 0
  expect obj["sdk"]  is string and obj["sdk"].size  > 0
```

Keep all existing assertions. Run the host suite the usual nodus way and confirm
green, plus `examples`/image builds still compile.

> **Invoke the Toit skills** (toit-conventions, toit-exe, toit-package) before
> editing — match nodus's existing `report.toit` style (it's terse, no envelope).

## Done / verify end-to-end

After this lands and a node reflashes + reports:
- The gateway's node row populates `chip`/`sdk` (porta ingests them best-effort).
- `porta run <app.toit> -d <node>` stops blocking and either deploys (SDK match)
  or refuses with both versions named (mismatch). That HW smoke is the porta-side
  acceptance for `/tools/toit` Phase 1.

## Not in scope (porta Phase 2, separate)

The nested `firmware.config["porta"]` gateway-address read (replacing the
hardcoded `GATEWAY-HOST` in `supervisor.toit`) and `porta flash` envelope
provisioning are Phase 2 — tracked separately. This task is **only** the two
report identity keys.
