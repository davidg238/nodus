import expect show *
import ..loop show Loop

main:
  loop := Loop --kp=2.0 --ti=5.0 --ks=1 --pv=50.0 --k=1.0 --tau=10.0

  // Snapshot reflects construction.
  s := loop.snapshot
  expect-equals 50.0 s.pv
  expect-equals true s.auto

  // nudge-sp moves the operator setpoint (manual setpoint), last-write-wins.
  loop.nudge-sp 5.0
  loop.set-sp 70.0          // gateway write wins (later)
  expect-equals 70.0 loop.snapshot.sp-manual

  // toggle-auto flips mode.
  expect-equals true loop.snapshot.auto
  loop.toggle-auto
  expect-equals false loop.snapshot.auto

  // In manual, nudge-out changes manual output; clamped to [0,100].
  loop.nudge-out 200.0
  expect loop.snapshot.out-manual <= 100.0
  loop.nudge-out -500.0
  expect loop.snapshot.out-manual >= 0.0

  // set-tuning updates kp and the tracked ti.
  loop.set-tuning 3.5 8.0
  expect-equals 3.5 loop.snapshot.kp
  expect-equals 8.0 loop.snapshot.ti

  // tick advances the closed loop without throwing; pv stays in range.
  loop.toggle-auto          // back to auto
  loop.set-sp 60.0
  200.repeat: loop.tick 0.25
  expect (loop.snapshot.pv >= 0.0 and loop.snapshot.pv <= 100.0)
