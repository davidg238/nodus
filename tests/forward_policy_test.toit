// Copyright (c) 2026 Ekorau LLC

// tests/forward_policy_test.toit — pure forwarding-policy logic.
import expect show *
import system.storage
import nodus.forward_policy show level-token parse-level resolve-forward-policy default-forward-policy should-ship FORWARD-KEY load-forward-policy save-forward-policy stream-due

main:
  // level-token: SDK int → lowercase porta vocab token (index == level int).
  expect-equals "trace" (level-token 0)
  expect-equals "warn"  (level-token 3)
  expect-equals "fatal" (level-token 5)

  // parse-level: lowercase token → int; unknown token → null (bad level rejected).
  expect-equals 3 (parse-level "warn")
  expect-equals 5 (parse-level "fatal")
  expect-equals 0 (parse-level "trace")
  expect-null (parse-level "shout")
  expect-null (parse-level "WARN")   // case-sensitive: porta vocab is lowercase

  // default-forward-policy: every gate OFF, log min-level WARN (conservative default).
  d := default-forward-policy
  expect-equals false d["print"]["on"]
  expect-equals false d["log"]["on"]
  expect-equals 3 d["log"]["level"]
  expect-equals false d["telemetry"]["on"]

  // resolve: absolute semantics — only the streams present in the args are on.
  p := resolve-forward-policy {
    "print": {"on": false},
    "log": {"on": true, "level": "warn"},
    "telemetry": {"on": true},
  }
  expect-equals false p["print"]["on"]
  expect-equals true  p["log"]["on"]
  expect-equals 3     p["log"]["level"]        // "warn" → int 3
  expect-equals true  p["telemetry"]["on"]

  // Omitted stream key ⇒ that stream off (the command is the whole policy, not a patch).
  q := resolve-forward-policy {"telemetry": {"on": true}}
  expect-equals false q["print"]["on"]
  expect-equals false q["log"]["on"]
  expect-equals true  q["telemetry"]["on"]

  // log with no explicit level ⇒ keep default WARN; a bad level is rejected → keep WARN.
  r := resolve-forward-policy {"log": {"on": true}}
  expect-equals 3 r["log"]["level"]
  bad := resolve-forward-policy {"log": {"on": true, "level": "shout"}}
  expect-equals 3 bad["log"]["level"]

  // explicit level other than warn carries through.
  e := resolve-forward-policy {"log": {"on": true, "level": "error"}}
  expect-equals 4 e["log"]["level"]

  // every_s (always-on cadence) preserved when present, omitted otherwise.
  c := resolve-forward-policy {"telemetry": {"on": true, "every_s": 300}}
  expect-equals 300 c["telemetry"]["every_s"]
  expect-not (c["print"].contains "every_s")

  // should-ship: gate enriched wire entries against a policy.
  pol := resolve-forward-policy {"log": {"on": true, "level": "warn"}, "telemetry": {"on": true}}
  expect-not (should-ship {"kind": "print", "text": "x"} pol)
  expect (should-ship {"kind": "metric", "name": "pm", "value": 1} pol)
  expect (should-ship {"kind": "panic", "text": "b64"} pol)
  expect (should-ship {"kind": "log", "level": "warn", "text": "w"} pol)
  expect (should-ship {"kind": "log", "level": "error", "text": "e"} pol)
  expect-not (should-ship {"kind": "log", "level": "info", "text": "i"} pol)

  // FATAL log ships regardless of the log gate (must-deliver subset).
  logoff := resolve-forward-policy {"telemetry": {"on": true}}   // log omitted ⇒ off
  expect-not (should-ship {"kind": "log", "level": "warn", "text": "w"} logoff)
  expect (should-ship {"kind": "log", "level": "fatal", "text": "boom"} logoff)
  expect (should-ship {"kind": "panic", "text": "b64"} logoff)
  expect (should-ship {"kind": "metric", "name": "m", "value": 2} logoff)

  // all-off default: only panic + fatal survive.
  off := default-forward-policy
  expect-not (should-ship {"kind": "metric", "name": "m", "value": 1} off)
  expect-not (should-ship {"kind": "print", "text": "p"} off)
  expect-not (should-ship {"kind": "log", "level": "error", "text": "e"} off)
  expect (should-ship {"kind": "log", "level": "fatal", "text": "f"} off)
  expect (should-ship {"kind": "panic", "text": "b64"} off)

  // a log line missing a parseable level ships when log is on (e.g. dropped markers).
  ondefault := resolve-forward-policy {"log": {"on": true}}
  expect (should-ship {"kind": "log", "text": "log: dropped 2"} ondefault)
  expect-not (should-ship {"kind": "log", "text": "log: dropped 2"} off)

  // #13 regression — the always-on forward gate MUST survive a reset (deep-sleep AND
  // panic-reboot). The pre-(b) `set-console` gate was runtime-only, so a panic silently
  // killed telemetry forwarding; (b) persists the resolved policy in the supervisor's
  // storage bucket. Bucket values round-trip through `tison` for BOTH --ram and --flash
  // (system/storage.toit: []= → tison.encode, get → tison.decode), so this --ram round-trip
  // faithfully exercises the on-device flash serialization. HW-confirmed on fwkb 2026-06-12:
  // gate stayed on across a commanded reboot (kept shipping telemetry post-reset).
  bucket := storage.Bucket.open --ram "porta/forward-test"
  bucket.remove FORWARD-KEY        // clean slate for a repeatable run
  // Default (unprovisioned) gate is off — a metric must NOT ship.
  expect-not (should-ship {"kind": "metric", "name": "pm2_5", "value": 12} (load-forward-policy bucket))
  save-forward-policy bucket (resolve-forward-policy {"telemetry": {"on": true}})
  back := load-forward-policy bucket
  // The gate the consumer (should-ship) actually reads must still be on after the
  // serialized round-trip — telemetry survives the reset, print stays off.
  expect (should-ship {"kind": "metric", "name": "pm2_5", "value": 12} back)
  expect-not (should-ship {"kind": "print", "text": "x"} back)
  expect-equals true back["telemetry"]["on"]
  expect-equals false back["print"]["on"]
  bucket.remove FORWARD-KEY

  // stream-due: with no every_s the stream is always due (coalesce with the window).
  // With every_s set, it is due only once that many seconds have elapsed since last ship.
  expect (stream-due {"on": true} --now-us=10_000_000 --last-us=0)              // no every_s
  expect (stream-due {"on": true, "every_s": 300} --now-us=0 --last-us=0)        // never shipped (last 0)
  expect-not (stream-due {"on": true, "every_s": 300} --now-us=100_000_000 --last-us=1)   // 100s < 300s
  expect (stream-due {"on": true, "every_s": 300} --now-us=301_000_000 --last-us=1_000_000) // 300s elapsed

  print "forward_policy OK"
