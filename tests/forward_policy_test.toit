// tests/forward_policy_test.toit — pure forwarding-policy logic.
import expect show *
import nodus.forward_policy show level-token parse-level resolve-forward-policy default-forward-policy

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

  print "forward_policy level helpers OK"
