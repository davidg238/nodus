import expect show *
import ..loop show Loop

main:
  loop := Loop --kp=2.0 --ti=5.0 --ks=-1 --pv=50.0 --k=1.0 --tau=10.0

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

  // Closed loop in auto converges pv to the setpoint. The pid2 controller derives
  // its own dT from the wall clock (Time.monotonic-us) and ramps the setpoint at a
  // real 1.0 unit/s velocity limit, so this must run in real time: 240 ticks at a
  // real 250 ms each = 60 s, enough to ramp 20->70 (~50 s) and settle. ks=-1 (the
  // controller's reverse-acting default); ks=1 gives positive feedback and rails.
  conv := Loop --kp=2.0 --ti=5.0 --ks=-1 --pv=20.0 --k=1.0 --tau=8.0
  conv.set-sp 70.0
  240.repeat:
    conv.tick 0.25
    sleep --ms=250
  expect (conv.snapshot.pv - 70.0).abs < 2.0
