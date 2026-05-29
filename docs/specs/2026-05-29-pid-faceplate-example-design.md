# PID Faceplate Example — Design

**Date:** 2026-05-29
**Status:** Approved (brainstorm)
**Location:** `nodus/examples/pid-faceplate/`

## 1. Summary

A self-contained node payload that runs a closed PID control loop against a
simulated process, renders a classic process-control **faceplate** on the fwkb
(Keyboard FeatherWing) TFT, and lets a local operator drive it with the board's
jog/D-pad. It additionally integrates with the porta gateway: it streams the
live loop state up as telemetry and accepts setpoint/tuning changes down as
device config.

It is a "cherry-pick" of the faceplate idea from `controls_experiment` (the
128×128 tank-level demo), re-implemented for current hardware and libraries:

- control algorithm + UI hooks come from the **`pid2`** package (`PI-Controller`),
- the display + input come from the **`fw_keyboard`** package,
- the inter-task transport is **not** pubsub (see §4).

## 2. Why this shape

The original `controls_experiment` used pubsub (and earlier an observer pattern)
*only* because it split the control scheme and the UI across separate containers.
This example is **one payload, one container, one node**, so the controller, UI,
and input are just tasks sharing a single in-process object. No broker, no
serialization.

The display library also changed: `controls_experiment` targets pixel_display
**1.x** (drawing contexts + textures); `fw_keyboard` pulls pixel_display **2.x**
(composable elements). So the drawing layer is rewritten, not copied; only the
faceplate *layout and structure* port over. The screen is **320×240 landscape**
(vs the original 128×128), and we render the faceplate in a **160×240 half**.

## 3. Hardware & dependencies

**Board:** Keyboard FeatherWing Rev 2 on ESP32 (the "fwkb" node).

- **Display:** `fw_keyboard` `Keyboard-Driver.display` → `PixelDisplay` (true-color,
  320×240, `ColorTft` over SPI). Faceplate occupies the left **160×240**.
- **Input:** `fw_keyboard` BBQ10Keyboard (I2C 0x1F) D-pad. `KeyEvent {id, state}`;
  ids: `KEY_U=0x01, KEY_D=0x02, KEY_L=0x03, KEY_R=0x04, KEY_S=0x05`; states:
  press=0x01, hold=0x02, release=0x03.
- **Controller:** `pid2` `PI-Controller` — fields used: `pv`, `sp` (post-ramp),
  `sp-manual`, `out-manual`, `auto`, `kp`, `ti`, `ks`; methods `update pv -> out`,
  `tune --kp --ti --ks`, and `sp-limiter` (Velocity-Limit).

**Package deps** (`examples/pid-faceplate/package.yaml`): path-dep `nodus`
(ControlService + TelemetryService clients) plus `fw_keyboard`, `pid2`,
`color_tft`, `pixel_display`.

**Risk (plan Phase 0):** nodus is SDK-pinned to `v2.0.0-alpha.192`; the example
adds `color_tft ^2.1.0` + `pixel_display ^2.9.0`. fw_keyboard already runs on the
current toit, but the full set must be verified to resolve/build together before
UI work begins.

## 4. Architecture

Lifecycle: an **always-on `run-loop`** payload (same infra as the always-on vin),
installed with `--lifecycle run-loop` on an always-on node. The loop and UI never
return.

### 4.1 The shared object (replaces pubsub)

A single Toit `monitor`, `Loop`, owns the one `PI-Controller` instance plus the
simulated PV. All tasks touch the loop only through monitor methods, which
serializes access (no torn reads, no broker):

```
monitor Loop:
  tick dT/Duration           # out = ctrl.update pv ; pv = sim.step pv out dT
  nudge-sp delta/num         # ctrl.sp-manual += delta   (clamped to scale)
  nudge-out delta/num        # ctrl.out-manual += delta  (manual only; clamped)
  toggle-auto                # ctrl.auto = not ctrl.auto
  set-tuning kp/float ti/float  # ctrl.tune ...
  set-sp sp/float            # ctrl.sp-manual = sp
  snapshot -> Snapshot       # {pv, sp, out, auto, kp, ti}
```

**Last-write-wins** falls out naturally: whichever task calls a setter last wins;
the monitor only guarantees atomicity.

### 4.2 Tasks (all in the one container)

| Task | Cadence | Responsibility |
|------|---------|----------------|
| control | fixed `dT` = **250 ms** | `loop.tick dT` (PID update + sim step) |
| ui | ~200 ms | `loop.snapshot` → update faceplate elements |
| jog | blocking | read BBQ10 key events → `nudge-sp`/`nudge-out`/`toggle-auto` |
| telemetry | ~5 s | `loop.snapshot` → report `pv/sp/out/auto` |
| config | ~5 s | poll `ControlService` → apply changed keys (edge-triggered) |

### 4.3 Modules (focused, host-testable where it matters)

- `process_sim.toit` — first-order lag: `step pv out dT -> pv'`
  (`pv' = pv + (K*out − pv) * dT/tau`). Pure math; unit-tested.
- `loop.toit` — the `Loop` monitor wrapping `PI-Controller` + sim. Logic
  unit-tested: clamping, auto/manual transition (via pid2), last-write-wins.
- `faceplate_ui.toit` — builds + updates the 160×240 faceplate elements; the
  value→pixel mapping is a pure function, unit-tested.
- `pid_faceplate.toit` — `main`: init hardware, build `Loop`, spawn the tasks.

## 5. Faceplate UI (160×240, pixel_display 2.x)

Built the idiomatic 2.x way: create elements once, then update their properties
from each `snapshot` (the display diffs and repaints; no full clear).

Elements (same information as the original tank-level rendering, re-laid out for
the taller strip):

- vertical **0–100 axis** with tick marks and `0 / 50 / 100` labels,
- **PV** bar — cyan, height ∝ pv,
- **SP** marker — arrow at the sp height,
- **output** bar — green, length/height ∝ out,
- **A/M** indicator — green "A" (auto) / red "M" (manual),
- numeric **PV / SP / OUT** text readouts.

The right 160×240 half is left free for a later phase (numeric/tuning readout or
a trend strip).

## 6. Jog mapping (BBQ10 D-pad, act on key-press)

| Key | Action |
|-----|--------|
| Up / Down | SP +1 / −1 (`nudge-sp`) |
| Left / Right | manual output −1 / +1 (`nudge-out`; ignored in auto) |
| Select | toggle Auto/Manual (`toggle-auto`) |

Mirrors the original `spi/spd/coi/cod/!a`. Hold-to-repeat/accel is a later
enhancement, not in scope for v1.

## 7. Gateway integration

App name: **`pid-faceplate`**.

### 7.1 Telemetry up

Every ~5 s, report `pv`, `sp`, `out` as typed-float metrics and `auto` via
`TelemetryServiceClient`. Requires `device set-console on` (telemetry forwarding
is off by default — confirmed in the vin soak).

### 7.2 Config down (edge-triggered)

Gateway-settable keys via `device set pid-faceplate <key> <value>`: `kp`, `ti`,
`sp`. The config task polls `ControlService` and applies a key **only when its
value changes** from the last-applied value.

### 7.3 Authority model — last-write-wins, made coherent

Both the local jog and the remote gateway can change setpoint (and the gateway
can change tuning). The rule is last-write-wins, made consistent by *where* each
writer's state lives:

- **Jog changes** are applied to the live controller in **RAM only** — they are
  **never written to NVS**. They appear in the UI and in telemetry.
- **Gateway changes** live in **NVS** (the node config plane) and are read by the
  config task **edge-triggered**.

Consequences:

1. Between gateway writes, the operator's local SP stands — the config poller
   sees no NVS change, so it does not re-apply and clobber the operator.
2. When the gateway *does* change a key, that write wins (the poller sees the
   change and applies it).
3. The supervisor's D5 observed-config echo reports the **NVS** blob (untouched
   by the jog), so porta sees desired==observed and **never self-heals against
   the operator**. The live operator value travels only via telemetry, not the
   config-echo.

Trade-off (accepted): operator jog changes are **lost on reboot** — the
controller re-seeds from NVS config. Fine for a demo.

## 8. Error handling

- Hardware init failure (I2C jog / SPI TFT) → log and fail so the supervisor
  restarts the container.
- `TelemetryService` / `ControlService` unavailable → best-effort: skip that
  cycle (mirrors control-demo).
- UI draw exceptions → caught in the ui task, logged, loop continues.
- The control task is wrapped so it never silently dies (a dead control task =
  a frozen process).

## 9. Testing

- **Host unit tests:** `process_sim` (step math + convergence to setpoint),
  `Loop` (last-write-wins, output/SP clamping, auto↔manual transition through
  pid2), faceplate value→pixel mapping.
- **Upstream:** `pid2` is already tested in its own package.
- **On-device integration (fwkb):** display render, jog read, telemetry/config
  round-trip — verified on hardware like the unified soak.

## 10. Implementation phasing (for writing-plans)

- **P1 — Core loop (host):** first, a quick check that `fw_keyboard` + `pid2` +
  `color_tft` + `pixel_display` resolve/build with nodus on SDK
  `v2.0.0-alpha.192` (expected to coexist — folded in here, not a separate
  phase). Then `process_sim` + `Loop` + control task; host test proves the loop
  converges PV→SP. No hardware.
- **P2 — Faceplate UI:** render the 160×240 faceplate on the real display.
- **P3 — Jog input:** wire the BBQ10 D-pad to the `Loop` setters.
- **P4 — Gateway integration:** telemetry up + edge-triggered config down.

## 11. Out of scope (v1)

- The right-half UI panel (trend/tuning readout).
- Hold-to-repeat / acceleration on the jog.
- Persisting operator changes across reboot.
- Multiple loops / multiple faceplates.
- Any porta gateway code changes (none required — config/telemetry planes
  already accept arbitrary keys).
