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
