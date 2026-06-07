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

With the `nodus` dev tool (builds + delivers in one step):

```bash
PORTA_SERVER=http://<gw>:6970 nodus run examples/pid-faceplate/pid_faceplate.toit \
    -d <node> --lifecycle run-loop --trigger boot
porta device set-power-mode always-on -d <node>
porta device set-forward -d <node> --print off --log on --telemetry on
```

> Forwarding now uses the absolute `set-forward` verb (the old `set-console` toggle was
> retired in the northbound-channels work); `--telemetry on` is what forwards `pv`/`sp`/`out`.

Then verify on the device: the faceplate renders; PV converges to SP in AUTO; jog
Up/Down moves SP, Select toggles AUTO/MAN, Left/Right moves output in MAN; telemetry
`pv`/`sp`/`out` update; `porta device set pid-faceplate sp 80` moves the live setpoint and an
operator jog between gateway writes is not reverted.

## Status / known limitation (rehabbed 2026-06-07)

**Rehabbed to current nodus** (northbound-channels a/b/c + the metric-timestamp fix): builds
clean, 5/5 host suites pass, telemetry uses the current `report` API and `set-forward`
forwarding. The remaining open issue is memory on a classic (no-PSRAM) ESP32.

**OOM background — a memory-budget / fragmentation wall, not a leak:** the app's own heap
stays flat; the *system* heap exhausts. The TrueColor `pixel_display` strip canvases are
**external (non-compactable) ByteArrays** allocated/freed every redraw; variable-sized, they
fragment the malloc heap until a contiguous block can't be found, and the **supervisor's
poll** is the allocation that fails. A 320×240 true-color GUI + WiFi + the always-on
supervisor + the control loop is a tight fit in the classic ESP32's ~240 KB internal heap.

**Mitigations applied here (2026-06-07):**
- `faceplate.draw-frame` caps `display.max-patch-size` (default 6000 → `MAX-PATCH-SIZE` 600)
  so every redraw allocates small, near-uniform-height strips the allocator can recycle,
  instead of letting a narrow dirty rect grow a tall, oddly-sized canvas.
- The redraw gate is coarsened from 0.1 to whole units, cutting redraws ~10× through the
  convergence transient (the window where it fragmented to OOM).
- (Earlier, kept: change-gated redraws — only mutate/`draw` when a shown value moved.)

These reduce both peak allocation and churn; whether they get a no-PSRAM ESP32 past the
convergence transient is being measured on HW (`MAX-PATCH-SIZE` is the tuning knob).

**To run robustly regardless:** use a board with **PSRAM** (canvas buffers land off the
internal heap) — ESP32-WROVER / ESP32-S3 — or shrink the footprint further (a lower-bit-depth
`pixel_display` flavor such as gray-scale/several-color = 1 byte/px instead of true-color's 3,
which needs a matching TFT driver; or marker-based readouts to shrink dirty rectangles).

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
