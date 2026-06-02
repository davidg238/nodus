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

## Status / known limitation (2026-06-01)

**Not yet hardware-verified end-to-end: it OOMs on a classic (no-PSRAM) ESP32.** The code
is correct — the faceplate renders and PV converges — but the node runs out of memory
within ~1 minute. This is a **memory-budget / fragmentation wall**, not a leak:

- The app's own heap stays flat. What exhausts is the *system* heap: the TrueColor 320-wide
  `pixel_display` strip canvases are ~7.5 KB **external (non-compactable) ByteArrays**;
  allocated/freed every redraw they fragment the malloc heap until a contiguous block can't
  be found, and the **supervisor's poll** is the allocation that fails
  (`run-always-on supervisor.toit:267`).
- A 320×240 true-color GUI + WiFi + the always-on supervisor + the control loop does not fit
  the classic ESP32's ~240 KB internal heap.

What was tried and ruled out: keyboard FIFO churn (none), slower config/telemetry cadence
(not the cause), and **change-gated redraws** — `faceplate.update` now only mutates an
element when its 0.1-rounded value changes and skips `display.draw` when nothing moved
(kept, it's a real improvement, but the churn is largely UI-rate-independent and it still
OOMs during the convergence transient).

**To actually run this:** use a board with **PSRAM** (so canvas buffers land off the
internal heap) — e.g. an ESP32-WROVER module or an ESP32-S3 — or shrink the display
footprint substantially.

## Reading a node crash (panic decode)

When a node prints a base64 `jag decode …` blob on the serial console, decode it with the
matching program snapshot:

```bash
# The blob carries the program UUID; jag looks for <uuid>.snapshot in its cache.
cp supervisor.snapshot ~/.local/state/toit/snapshots/<uuid>.snapshot   # or pf.snapshot / vin.snapshot
jag decode '<base64-blob>'
```

Snapshots for the deployed images live at the nodus repo root (`supervisor.snapshot`,
`pf.snapshot`, `vin.snapshot`) and the firmware as `firmware-esp32.envelope`. (Open item:
have porta retain each image's `.snapshot` at `container install` so any node crash is
decodable without hunting for the snapshot.)
