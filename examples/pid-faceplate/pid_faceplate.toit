// examples/pid-faceplate/pid_faceplate.toit — PID faceplate example.
// Always-on run-loop payload: control + ui + jog + telemetry + config tasks share
// one Loop monitor. The control task ticks the PI loop, the ui task redraws the
// faceplate, the jog task applies operator key presses, and the gateway tasks push
// telemetry up and pull edge-triggered config down.
import monitor show Channel
import fw_keyboard show Keyboard-Driver
import .loop show Loop
import .faceplate show Faceplate
import .jog show jog-task
import .gateway show telemetry-task config-task

DT    ::= 0.25   // Control period, seconds (pinned by the convergence test).
UI-MS ::= 200
KS    ::= -1     // Reverse-acting; the value the convergence test verified.

main:
  loop := Loop --kp=2.0 --ti=5.0 --ks=KS --pv=20.0 --k=1.0 --tau=8.0

  fw := Keyboard-Driver
  fw.on
  faceplate := Faceplate --display=fw.display
  faceplate.draw-frame

  // Jog: keyboard events -> channel -> jog-task. key-events-to blocks forever, so it
  // runs in its own task.
  key-chan := Channel 16
  task:: fw.keyboard.key-events-to key-chan
  task:: jog-task loop key-chan

  // Control loop at fixed DT.
  task::
    while true:
      loop.tick DT
      sleep --ms=(DT * 1000).round

  // UI redraw.
  task::
    while true:
      faceplate.update loop.snapshot
      sleep --ms=UI-MS

  // Gateway integration: telemetry up, edge-triggered config down.
  task:: telemetry-task loop
  task:: config-task loop

  // Keep main alive.
  while true: sleep --ms=10_000
