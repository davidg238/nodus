// device/report.toit — builds the per-wake state-report body the node PUTs to
// the gateway (WRQ "report?id=<mac>"): observed apps + a small health struct.
import system
import encoding.json
import .inventory show Inventory InstalledApp

/**
Builds the report body as a JSON object {"apps":{name:{crc,runlevel,lifecycle,triggers}},
  "config":{app:{key:value}}, "health":{uptime_us,wakes,reset,reset_code,report_interval}, "chip":..., "sdk":...}.
  $config is the node's applied per-app config blob (see device/config_store.toit); it
  defaults to empty. Carries no per-app logs and is bounded by the app/config count.
  $uptime-us is monotonic time; $wakes is the cumulative wake count. $reset is the neutral
  reset category for this boot (porta PROTOCOL.md §3.1 vocabulary: power-on, deep-sleep,
  software, external, watchdog, panic, brownout, unknown) so the gateway can tell a
  watchdog/panic/brownout reset from a normal boot without knowing platform enums;
  $reset-code is the raw platform code (esp32 RESET-* int) alongside it, diagnostic only —
  the gateway records but never interprets it. $report-interval is the node's effective
  check-in cadence in seconds — its report-loop period when always-on, else its
  poll-interval — so the gateway calibrates its next-check-in gauge without knowing
  nodus-internal timing. The node does the platform→vocabulary
  mapping (see reset_category.toit). The top-level "chip" ($system.architecture) and "sdk"
  ($system.vm-sdk-version) keys carry the firmware identity the gateway uses to guard
  SDK-matched image deploys.
*/
build-report inventory/Inventory --config/Map={:} --uptime-us/int --wakes/int --reset/string --reset-code/int --report-interval/int -> ByteArray:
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
    "health": {"uptime_us": uptime-us, "wakes": wakes, "reset": reset, "reset_code": reset-code, "report_interval": report-interval},
    "chip": system.architecture,
    "sdk": system.vm-sdk-version,
  }
