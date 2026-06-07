// tests/forward_policy_test.toit — pure forwarding-policy logic.
import expect show *
import nodus.forward_policy show level-token parse-level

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

  print "forward_policy level helpers OK"
