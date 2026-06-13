// Copyright (c) 2026 Ekorau LLC

// tests/node_config_test.toit — pure config logic: awake-window resolver,
// set-mode validation, node_config echo builder.
import expect show *
import nodus.node_config show *
import nodus.forward_policy show resolve-forward-policy default-forward-policy

main:
  test-resolve-awake-windows
  test-validate-set-mode
  test-build-node-config
  test-watchdog-budget
  test-forward-echo

test-resolve-awake-windows:
  // Unprovisioned (nulls) → today's defaults.
  d := resolve-awake-windows null null
  expect-equals 5 d.min-s
  expect-equals 20 d.max-s
  // Provisioned values pass through.
  p := resolve-awake-windows 3 30
  expect-equals 3 p.min-s
  expect-equals 30 p.max-s
  // Floor never exceeds the ceiling: a too-large min is clamped down.
  c := resolve-awake-windows 50 10
  expect-equals 10 c.min-s
  expect-equals 10 c.max-s

test-validate-set-mode:
  // always-on: mode only, always valid.
  expect-null (validate-set-mode {"mode": "always-on"})
  // deep-sleep: requires positive max_awake_s + max_asleep_s.
  expect-null (validate-set-mode {"mode": "deep-sleep", "max_awake_s": 20, "max_asleep_s": 300})
  // optional min_awake_s, must be <= max_awake_s.
  expect-null (validate-set-mode {"mode": "deep-sleep", "min_awake_s": 5, "max_awake_s": 20, "max_asleep_s": 300})
  expect-not-null (validate-set-mode {"mode": "deep-sleep", "min_awake_s": 25, "max_awake_s": 20, "max_asleep_s": 300})
  expect-not-null (validate-set-mode {"mode": "deep-sleep", "max_awake_s": 0, "max_asleep_s": 300})
  expect-not-null (validate-set-mode {"mode": "deep-sleep", "max_awake_s": 20})  // missing max_asleep_s
  expect-not-null (validate-set-mode {"mode": "deep-sleep", "max_asleep_s": 300})  // missing max_awake_s
  expect-not-null (validate-set-mode {"mode": "turbo"})  // unknown mode

  // always-on: loop_sleep_s optional + bounded (0 < v <= MAX-LOOP-SLEEP-S).
  expect-null     (validate-set-mode {"mode": "always-on"})
  expect-null     (validate-set-mode {"mode": "always-on", "loop_sleep_s": 300})
  expect-null     (validate-set-mode {"mode": "always-on", "loop_sleep_s": MAX-LOOP-SLEEP-S})
  expect-not-null (validate-set-mode {"mode": "always-on", "loop_sleep_s": 0})
  expect-not-null (validate-set-mode {"mode": "always-on", "loop_sleep_s": MAX-LOOP-SLEEP-S + 1})
  expect-not-null (validate-set-mode {"mode": "always-on", "loop_sleep_s": "x"})

test-build-node-config:
  ds := build-node-config --mode="deep-sleep" --cadence-s=300 --min-awake-s=5 --max-awake-s=20 --name="door"
  expect-equals "deep-sleep" ds["mode"]
  expect-equals 5 ds["min_awake_s"]
  expect-equals 20 ds["max_awake_s"]
  expect-equals 300 ds["max_asleep_s"]   // cadence echoed as max_asleep_s
  expect-not (ds.contains "loop_sleep_s")
  expect-equals "door" ds["name"]

  ao := build-node-config --mode="always-on" --cadence-s=60 --min-awake-s=5 --max-awake-s=20 --name=null
  expect-equals "always-on" ao["mode"]
  expect-equals 60 ao["loop_sleep_s"]
  expect-not (ao.contains "max_asleep_s")
  expect-not (ao.contains "max_awake_s")
  expect-not (ao.contains "name")        // unnamed → key omitted

test-watchdog-budget:
  // 60s sleep + caps (15+30+10+20) + margin 30 = 165s.
  expect-equals 165_000 (watchdog-budget-ms 60 --link=15 --poll=30 --stop=10 --flush=20 --margin=30)
  // 300s sleep → 405s.
  expect-equals 405_000 (watchdog-budget-ms 300 --link=15 --poll=30 --stop=10 --flush=20 --margin=30)

test-forward-echo:
  // forward echo (#15): resolved policy → wire form, int level → token, every_s through.
  fwd := resolve-forward-policy {
    "print": {"on": true},
    "log": {"on": true, "level": "error"},
    "telemetry": {"on": false, "every_s": 300},
  }
  cfg := build-node-config --mode="always-on" --cadence-s=60 --min-awake-s=5 --max-awake-s=20 --name="fwkb" --forward=fwd
  expect-equals true cfg["forward"]["print"]["on"]
  expect-not (cfg["forward"]["print"].contains "level")
  expect-equals true cfg["forward"]["log"]["on"]
  expect-equals "error" cfg["forward"]["log"]["level"]   // Int 4 → wire token.
  expect-equals false cfg["forward"]["telemetry"]["on"]
  expect-equals 300 cfg["forward"]["telemetry"]["every_s"]
  expect-not (cfg["forward"]["log"].contains "every_s")

  // The unprovisioned default echoes all-off — a silently-off gate becomes visible.
  dflt := build-node-config --mode="always-on" --cadence-s=60 --min-awake-s=5 --max-awake-s=20 --name=null --forward=default-forward-policy
  expect-equals false dflt["forward"]["print"]["on"]
  expect-equals false dflt["forward"]["log"]["on"]
  expect-equals "warn" dflt["forward"]["log"]["level"]
  expect-equals false dflt["forward"]["telemetry"]["on"]

  // No --forward (legacy callers) → no key.
  bare := build-node-config --mode="always-on" --cadence-s=60 --min-awake-s=5 --max-awake-s=20 --name=null
  expect-not (bare.contains "forward")
