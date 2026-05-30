# pid-faceplate

A nodus example: a `pid2` PI control loop driving a simulated first-order process,
rendered as a faceplate on the fw_keyboard 160×240 TFT, with jog/D-pad operator
input and porta integration (telemetry up + edge-triggered config down).

It is an **always-on `run-loop` payload**, one container. A single Toit `monitor`
(`Loop`) owns the `PI-Controller` + `ProcessSim`; the control, ui, jog, telemetry,
and config tasks all touch it through monitor methods (last-write-wins).

## Layout

- `process_sim.toit` — first-order lag process model (pure, host-tested).
- `loop.toit` — `Loop` monitor (PI-Controller + ProcessSim) + `Snapshot` (host-tested).
- `faceplate.toit` — geometry value→pixel (pure, host-tested) + the `Faceplate`
  renderer on the pixel_display 2.x Element API.
- `jog.toit` — key-id→action mapping (host-tested) + the jog task.
- `gateway.toit` — `ConfigTracker` edge-detect (host-tested) + telemetry/config tasks.
- `pid_faceplate.toit` — `main`: init hardware, build `Loop`, spawn tasks.
- `tests/` — `*_test.toit` host suites.

## Jog / D-pad mapping

The BBQ10 navigation cluster drives the loop:

| Key       | id   | Action                        |
|-----------|------|-------------------------------|
| Up        | 0x01 | setpoint +1                   |
| Down      | 0x02 | setpoint −1                   |
| Left      | 0x03 | output −1 (manual mode)       |
| Right     | 0x04 | output +1 (manual mode)       |
| Select    | 0x05 | toggle AUTO / MANUAL          |

## Gateway (porta) keys

Config is read edge-triggered from `ControlService` under app `pid-faceplate`, so a
gateway write only re-applies when its value *changes* — it never reverts an operator
jog made between gateway writes:

- `kp` — proportional gain (applied with `ti` via `set-tuning`).
- `ti` — integral time (seconds).
- `sp` — setpoint (0–100).

Telemetry (`pv`, `sp`, `out`, `auto`) is pushed up every 5 s. It is forwarded only
when the node console is on: `device set-console on -d <node>`.

## Build

```bash
toit compile -s -o pf.snapshot examples/pid-faceplate/pid_faceplate.toit
toit tool snapshot-to-image -m32 --format=binary -o pf.bin pf.snapshot
```

## Install (via the porta gateway)

Deliver as an always-on `run-loop` container to the fw_keyboard node:

```bash
container install pid-faceplate pf.bin -d <node> --lifecycle=run-loop
device set-power-mode always-on -d <node>
device set-console on -d <node>
```

Then verify on the device: the faceplate renders; PV converges to SP in AUTO; jog
Up/Down moves SP, Select toggles AUTO/MAN, Left/Right moves output in MAN; telemetry
`pv`/`sp`/`out` update; `device set pid-faceplate sp 80` moves the live setpoint and an
operator jog between gateway writes is not reverted.
