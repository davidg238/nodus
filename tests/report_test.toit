// Copyright (c) 2026 Ekorau LLC

import expect show *
import encoding.json
import uuid
import nodus.report show build-report
import nodus.inventory show Inventory InstalledApp
import nodus.triggers show Triggers

main:
  test-node-config-echo
  app := InstalledApp
      --name="blink"
      --id=(uuid.Uuid #[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15])
      --size=2048
      --crc=999
      --triggers=(Triggers --interval-s=30)
      --runlevel=3
  inv := Inventory {"blink": app}

  body := build-report inv --uptime-us=1_000_000 --wakes=7 --reset="watchdog" --reset-code=6
  obj := json.decode body
  expect-equals 999 obj["apps"]["blink"]["crc"]
  expect-equals 3 obj["apps"]["blink"]["runlevel"]
  expect-equals 30 obj["apps"]["blink"]["triggers"]["interval"]
  expect-equals 7 obj["health"]["wakes"]
  expect-equals 1_000_000 obj["health"]["uptime_us"]
  // health.reset is the neutral category; health.reset_code the raw esp32 code (6 = task-watchdog).
  expect-equals "watchdog" obj["health"]["reset"]
  expect-equals 6 obj["health"]["reset_code"]
  // health.poll_timeouts: cumulative gateway-window timeouts since boot (#16); default 0.
  expect-equals 0 obj["health"]["poll_timeouts"]
  // report_interval retired from health; node_config omitted unless explicitly built.
  expect-not (obj["health"].contains "report_interval")
  expect-not (obj.contains "node_config")
  expect-structural-equals {:} obj["config"]

  // poll_timeouts threads through when the caller passes a count (always-on loop).
  with-timeouts := json.decode (build-report inv --uptime-us=1 --wakes=2 --reset="power-on" --reset-code=1 --poll-timeouts=3)
  expect-equals 3 with-timeouts["health"]["poll_timeouts"]

  // The report carries the firmware identity (chip + sdk) as non-empty strings.
  // Exact values move with the host VM/toolchain, so assert presence and shape only.
  expect (obj.contains "chip")
  expect (obj.contains "sdk")
  expect (obj["chip"] is string and obj["chip"].size > 0)
  expect (obj["sdk"] is string and obj["sdk"].size > 0)
  // The report self-asserts its runtime family at the root: nodus is always "toit"
  // (porta PROTOCOL.md §3 kind enum). A constant — nodus only ever builds Toit images.
  expect-equals "toit" obj["kind"]

  // An empty inventory still produces a well-formed report; a normal power-on boot.
  empty := build-report Inventory.empty --uptime-us=5 --wakes=1 --reset="power-on" --reset-code=1
  empty-obj := json.decode empty
  expect-structural-equals {:} empty-obj["apps"]
  expect-equals "power-on" empty-obj["health"]["reset"]
  expect-equals 1 empty-obj["health"]["reset_code"]
  // report_interval retired from health; node_config omitted unless explicitly built.
  expect-not (empty-obj["health"].contains "report_interval")
  expect-not (empty-obj.contains "node_config")

  // The report carries the applied per-app config blob verbatim.
  with-config := build-report inv
      --config=({"blink": {"target": 21.5, "mode": "heat"}})
      --uptime-us=2
      --wakes=3
      --reset="power-on"
      --reset-code=1
  cfg := (json.decode with-config)["config"]
  expect-equals 21.5 cfg["blink"]["target"]
  expect-equals "heat" cfg["blink"]["mode"]

  // An omitted config defaults to an empty object (uniform body shape).
  expect-structural-equals {:} (json.decode empty)["config"]

  // The report echoes each app's declared lifecycle (parallel to runlevel).
  vin-app := InstalledApp --name="vin" --id=(uuid.Uuid.uuid5 "" "vin") --size=1 --crc=2 --triggers=(Triggers --boot) --runlevel=3 --lifecycle="run-loop"
  vin-body := build-report (Inventory {"vin": vin-app}) --uptime-us=0 --wakes=1 --reset="deep-sleep" --reset-code=8
  decoded := json.decode vin-body
  expect-equals "run-loop" decoded["apps"]["vin"]["lifecycle"]

test-node-config-echo:
  inv := Inventory.empty
  cfg := {"mode": "always-on", "loop_sleep_s": 60, "name": "vin"}
  body := build-report inv --uptime-us=0 --wakes=1 --reset="power-on" --reset-code=1 --node-config=cfg
  obj := json.decode body
  expect-structural-equals cfg obj["node_config"]
