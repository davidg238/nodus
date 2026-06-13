// Copyright (c) 2026 Ekorau LLC

import expect show *
import nodus.watchdog_service show WatchdogServiceProvider

main:
  // The provider delegates the RPC surface onto the registry, keyed on gid.
  p := WatchdogServiceProvider --max-restarts=3
  p.track "vin" 100
  expect (p.arm 100 1000 0)               // register
  expect-equals [] (p.expired 500_000)
  expect (p.checkin 100 600_000)
  expect-equals ["vin"] (p.expired 1_700_000)
  p.retrack "vin" 101                     // simulate a restart with a new gid
  expect-equals [] (p.expired 2_000_000)  // disarmed until re-register
  expect (p.arm 101 1000 2_000_000)
  expect-equals ["vin"] (p.expired 3_200_000)

  // untrack is delegated through the mutex onto the registry.
  p.untrack "vin"
  expect-equals [] (p.expired 3_200_000)  // no longer watched
  p.untrack "absent"                       // no-op

  // The watchdog-telemetry surface (max-restarts / restart-count / newly-abandoned) is
  // delegated through the mutex onto the registry, keyed by name.
  q := WatchdogServiceProvider --max-restarts=2
  expect-equals 2 q.max-restarts
  q.track "w" 1
  expect (q.arm 1 1000 0)
  expect-equals 0 (q.restart-count "w")
  expect-equals ["w"] (q.expired 2_000_000)
  q.retrack "w" 2                          // restart #1
  expect-equals 1 (q.restart-count "w")
  expect (q.arm 2 1000 2_000_000)
  expect-equals ["w"] (q.expired 4_000_000)
  q.retrack "w" 3                          // restart #2 -> at cap
  expect (q.arm 3 1000 4_000_000)          // fresh container re-armed, then wedges
  expect-equals [] (q.expired 6_000_000)   // at cap: not restartable
  expect-equals ["w"] (q.newly-abandoned 6_000_000) // at cap AND overdue -> abandoned once
  expect-equals [] (q.newly-abandoned 7_000_000)
  expect-equals 0 (q.restart-count "unknown")
