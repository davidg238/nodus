import expect show *
import nodus.watchdog_registry show WatchdogRegistry

main:
  // An armed payload that checks in on time is not expired.
  reg := WatchdogRegistry --max-restarts=3
  reg.track "vin" 100                    // container started, gid=100
  expect (reg.arm 100 1000 0)            // register: deadline 1000ms, t=0us
  expect-equals [] (reg.expired 500_000) // 0.5s < 1s deadline
  expect (reg.checkin 100 600_000)       // checkin at 0.6s
  expect-equals [] (reg.expired 1_400_000) // 0.8s since last checkin < 1s

  // Past the deadline with no checkin -> expired.
  expect-equals ["vin"] (reg.expired 1_700_000) // 1.1s since last checkin > 1s

  // An unarmed (never-registered) payload is never watched.
  reg2 := WatchdogRegistry --max-restarts=3
  reg2.track "svc" 200
  expect-equals [] (reg2.expired 9_999_999)

  // untrack stops watching a payload (e.g. it was removed); unknown name is a no-op.
  reg-u := WatchdogRegistry --max-restarts=3
  reg-u.track "vin" 1
  reg-u.arm 1 1000 0
  expect-equals ["vin"] (reg-u.expired 2_000_000)
  reg-u.untrack "vin"
  expect-equals [] (reg-u.expired 2_000_000)   // no longer watched
  reg-u.untrack "absent"                        // no-op, no throw

  // checkin/arm for an unknown gid is a no-op returning false.
  expect-not (reg2.checkin 999 0)
  expect-not (reg2.arm 999 1000 0)

  // retrack after a restart: new gid, disarmed, count bumped; restart cap halts.
  reg3 := WatchdogRegistry --max-restarts=2
  reg3.track "vin" 1
  reg3.arm 1 1000 0
  expect-equals ["vin"] (reg3.expired 2_000_000)
  reg3.retrack "vin" 2                  // restart #1, new gid=2
  expect-equals [] (reg3.expired 2_500_000) // disarmed until re-register
  reg3.arm 2 1000 2_500_000
  expect-equals ["vin"] (reg3.expired 4_000_000)
  reg3.retrack "vin" 3                  // restart #2 -> hits cap
  reg3.arm 3 1000 4_000_000
  expect-equals [] (reg3.expired 6_000_000) // over cap: give up, never expired again
