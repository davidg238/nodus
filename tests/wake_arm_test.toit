// Copyright (c) 2026 Ekorau LLC

// device/wake_arm_test.toit
import expect show *
import nodus.wake_arm show WakeArm resolve-wake-arm

main:
  // High-only pin: always wake-on-high (legacy behavior), level irrelevant.
  a := resolve-wake-arm --high-pins=[33] --low-pins=[] --levels={:}
  expect-equals (WakeArm --mask=(1 << 33) --on-any-high=true) a

  // Low-only pin: wake-on-low.
  b := resolve-wake-arm --high-pins=[] --low-pins=[5] --levels={:}
  expect-equals (WakeArm --mask=(1 << 5) --on-any-high=false) b

  // Both-edge pin currently LOW -> arm the opposite (rising / ANY_HIGH).
  c := resolve-wake-arm --high-pins=[0] --low-pins=[0] --levels={0: 0}
  expect-equals (WakeArm --mask=1 --on-any-high=true) c

  // Both-edge pin currently HIGH -> arm the opposite (falling / ALL_LOW).
  d := resolve-wake-arm --high-pins=[0] --low-pins=[0] --levels={0: 1}
  expect-equals (WakeArm --mask=1 --on-any-high=false) d

  // Nothing declared -> nothing to arm.
  expect-null (resolve-wake-arm --high-pins=[] --low-pins=[] --levels={:})

  // A both-edge pin with no recorded level defaults to low -> wake-on-high.
  e := resolve-wake-arm --high-pins=[0] --low-pins=[0] --levels={:}
  expect-equals (WakeArm --mask=1 --on-any-high=true) e

  // Conflicting directions in one sleep are unsupported (ext1 is single-mode).
  expect-throw "ext1 cannot arm both edges in one sleep":
    resolve-wake-arm --high-pins=[33] --low-pins=[5] --levels={:}

  print "wake_arm OK"
