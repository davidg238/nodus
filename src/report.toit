// Copyright (c) 2026 Ekorau LLC

// device/report.toit — builds the per-wake state-report body the node PUTs to
// the gateway (WRQ "report?id=<mac>"): observed apps + a small health struct.
import system
import encoding.json
import .inventory show Inventory InstalledApp

/**
The node's runtime/payload family (porta PROTOCOL.md §3 `kind` enum). nodus only ever
  runs Toit container images, so this is a constant; a Smalltalk node would report "st".
  Self-asserting it on every report keeps the gateway's `nodes.kind` correct and overwrites
  any stale off-vocabulary value (porta COALESCEs a non-empty kind over the stored one).
*/
RUNTIME-KIND ::= "toit"

/**
Builds the report body as a JSON object {"apps":{name:{crc,runlevel,lifecycle,triggers}},
  "config":{app:{key:value}}, "health":{uptime_us,wakes,reset,reset_code,poll_timeouts}, "chip":..., "sdk":...,
  "node_config":{...} (boot/on-change only)}.
  $config is the node's applied per-app config blob (see device/config_store.toit); it
  defaults to empty. Carries no per-app logs and is bounded by the app/config count.
  $uptime-us is monotonic time; $wakes is the cumulative wake count. $reset is the neutral
  reset category for this boot (porta PROTOCOL.md §3.1 vocabulary: power-on, deep-sleep,
  software, external, watchdog, panic, brownout, unknown) so the gateway can tell a
  watchdog/panic/brownout reset from a normal boot without knowing platform enums;
  $reset-code is the raw platform code (esp32 RESET-* int) alongside it, diagnostic only —
  the gateway records but never interprets it. $poll-timeouts is the cumulative count of
  expected gateway-window transients (deadline / TFTP retry exhaustion) that were degraded
  to WARN since boot; always-on loop callers pass the live counter, deep-sleep callers pass
  the default 0 (a failed deep-sleep poll never reaches report delivery). $node-config is
  the effective node-config echo block — included only on cold boot and on config change so
  the gateway can persist, display it, and derive liveness; omitted (null) on steady-state
  reports. The node does the platform→vocabulary mapping (see reset_category.toit). The
  top-level "chip" ($system.architecture) and "sdk" ($system.vm-sdk-version) keys carry
  the firmware identity the gateway uses to guard SDK-matched image deploys. The top-level
  "kind" ($RUNTIME-KIND, always "toit") self-asserts the node's runtime family per porta
  PROTOCOL.md §3, so the gateway's nodes.kind stays correct instead of relying on its default.
*/
build-report inventory/Inventory --config/Map={:} --uptime-us/int --wakes/int --reset/string --reset-code/int --poll-timeouts/int=0 --node-config/Map?=null -> ByteArray:
  apps := {:}
  inventory.apps.do: | name/string a/InstalledApp |
    apps[name] = {
      "crc": a.crc,
      "runlevel": a.runlevel,
      "lifecycle": a.lifecycle,
      "triggers": a.triggers.to-map,
    }
  obj := {
    "apps": apps,
    "config": config,
    "health": {"uptime_us": uptime-us, "wakes": wakes, "reset": reset, "reset_code": reset-code, "poll_timeouts": poll-timeouts},
    "chip": system.architecture,
    "sdk": system.vm-sdk-version,
    "kind": RUNTIME-KIND,
  }
  if node-config != null: obj["node_config"] = node-config
  return json.encode obj
