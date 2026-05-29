# PID Faceplate Example Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A nodus example that runs a pid2 PI control loop against a simulated process, renders a faceplate on the fwkb 160×240 TFT, takes jog/D-pad operator input, and integrates with porta (telemetry up + edge-triggered config down).

**Architecture:** One always-on `run-loop` payload, one container. A single Toit `monitor` (`Loop`) owns the `PI-Controller` + simulated process; control/ui/jog/telemetry/config tasks share it through monitor methods (replaces the original pubsub). Last-write-wins; jog writes live in RAM, gateway writes live in NVS and are read edge-triggered.

**Tech Stack:** Toit (SDK `v2.0.0-alpha.192`), `pid2` (PI-Controller), `fw_keyboard` (Keyboard-Driver display + BBQ10 keyboard), `color_tft`/`pixel_display` (drawing), `nodus` (ControlService + TelemetryService clients). Host tests via `expect`.

**Spec:** `docs/specs/2026-05-29-pid-faceplate-example-design.md`

---

## File Structure

All under `examples/pid-faceplate/`:

- `package.yaml` / `package.lock` — deps: path `nodus`, `fw_keyboard`, `pid2`, `color_tft`, `pixel_display`.
- `process_sim.toit` — `ProcessSim`: first-order lag process model. Pure; host-tested.
- `loop.toit` — `Loop` monitor wrapping `PI-Controller` + `ProcessSim`; `Snapshot` value class. Host-tested.
- `faceplate.toit` — `Faceplate`: geometry (value→pixel, pure, host-tested) + rendering on a display.
- `jog.toit` — `key-to-action`: pure key-id→action mapping (host-tested) + the jog task loop.
- `gateway.toit` — `ConfigTracker` (edge-detect, pure, host-tested) + telemetry/config task loops.
- `pid_faceplate.toit` — `main`: init hardware, build `Loop`, spawn tasks.
- `tests/` (in the example dir): `process_sim_test.toit`, `loop_test.toit`, `faceplate_test.toit`, `jog_test.toit`, `gateway_test.toit`.

**Phasing:** P1 core loop (host) → P2 faceplate UI → P3 jog → P4 gateway. P1 is fully host-testable and independently valuable.

---

## Phase 1 — Core loop (host-testable, no hardware)

### Task 1: Example skeleton + dependency build check

**Files:**
- Create: `examples/pid-faceplate/package.yaml`
- Create: `examples/pid-faceplate/package.lock`
- Create: `examples/pid-faceplate/pid_faceplate.toit`

- [ ] **Step 1: Write `package.yaml`**

```yaml
name: pid-faceplate
dependencies:
  nodus:
    path: ../..
  pid2:
    url: github.com/davidg238/pid2
    version: ^1.0.0
  fw_keyboard:
    url: github.com/davidg238/fw_keyboard
    version: ^1.0.5
  color_tft:
    url: github.com/toitware/toit-color-tft
    version: ^2.1.0
  pixel_display:
    url: github.com/toitware/toit-pixel-display
    version: ^2.9.0
```

- [ ] **Step 2: Write a placeholder main so the package resolves**

`examples/pid-faceplate/pid_faceplate.toit`:

```toit
// examples/pid-faceplate/pid_faceplate.toit — PID faceplate example (WIP).
main:
  print "pid-faceplate: skeleton"
```

- [ ] **Step 3: Resolve deps and confirm they coexist on the SDK pin**

Run: `cd examples/pid-faceplate && toit pkg install`
Expected: resolves with no version conflict; creates/updates `package.lock`. If `color_tft`/`pixel_display` conflict with the SDK pin, STOP and report (this is the de-risk check the spec folded into P1).

- [ ] **Step 4: Compile the skeleton**

Run: `toit compile -s -o /tmp/pf.snapshot examples/pid-faceplate/pid_faceplate.toit`
Expected: compiles clean.

- [ ] **Step 5: Commit**

```bash
git add examples/pid-faceplate/package.yaml examples/pid-faceplate/package.lock examples/pid-faceplate/pid_faceplate.toit
git commit -m "feat(pid-faceplate): example skeleton + deps resolve on SDK pin"
```

---

### Task 2: ProcessSim (first-order lag)

**Files:**
- Create: `examples/pid-faceplate/process_sim.toit`
- Test: `examples/pid-faceplate/tests/process_sim_test.toit`

Model: `pv' = pv + (k * out - pv) * (dT / tau)`, where `out` and `pv` are on a 0–100 scale, `dT`/`tau` in seconds. With `k=1.0`, steady-state `pv ≈ out`.

- [ ] **Step 1: Write the failing test**

`examples/pid-faceplate/tests/process_sim_test.toit`:

```toit
import expect show *
import ..process_sim show ProcessSim

main:
  // Seeded pv; one step moves pv toward k*out by the lag fraction.
  sim := ProcessSim --pv=50.0 --k=1.0 --tau=10.0
  // dT=1s, tau=10s, out=100 -> pv += (100-50)*(1/10) = 5 -> 55
  sim.step 100.0 1.0
  expect-equals 55.0 sim.pv

  // Converges toward out over many steps.
  sim2 := ProcessSim --pv=0.0 --k=1.0 --tau=5.0
  100.repeat: sim2.step 80.0 1.0
  expect (sim2.pv - 80.0).abs < 0.5

  // pv is clamped to [0,100].
  sim3 := ProcessSim --pv=0.0 --k=1.0 --tau=1.0
  sim3.step 0.0 10.0
  expect sim3.pv >= 0.0
```

- [ ] **Step 2: Run test, verify it fails**

Run: `toit examples/pid-faceplate/tests/process_sim_test.toit`
Expected: FAIL — `ProcessSim` not found.

- [ ] **Step 3: Implement `ProcessSim`**

`examples/pid-faceplate/process_sim.toit`:

```toit
// examples/pid-faceplate/process_sim.toit — first-order lag process model.
// pv' = pv + (k*out - pv) * (dT/tau). Pure; no I/O. Output/pv on a 0-100 scale.
class ProcessSim:
  pv  /float := ?
  k   /float
  tau /float

  constructor --pv/float=50.0 --k/float=1.0 --tau/float=10.0:
    this.pv = pv
    this.k = k
    this.tau = tau

  // Advance one step of dT seconds given controller output (0-100). Updates pv.
  step out/float dT/float -> none:
    pv = pv + (k * out - pv) * (dT / tau)
    if pv < 0.0:   pv = 0.0
    if pv > 100.0: pv = 100.0
```

- [ ] **Step 4: Run test, verify it passes**

Run: `toit examples/pid-faceplate/tests/process_sim_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add examples/pid-faceplate/process_sim.toit examples/pid-faceplate/tests/process_sim_test.toit
git commit -m "feat(pid-faceplate): ProcessSim first-order lag (host-tested)"
```

---

### Task 3: Loop monitor

**Files:**
- Create: `examples/pid-faceplate/loop.toit`
- Test: `examples/pid-faceplate/tests/loop_test.toit`

`Loop` owns the `PI-Controller` and `ProcessSim`. `Snapshot` is a plain value class read by ui/telemetry. Stores applied `kp`/`ti` (the controller has a public `kp` but no public `ti` getter, so `Loop` tracks `ti`).

- [ ] **Step 1: Write the failing test**

`examples/pid-faceplate/tests/loop_test.toit`:

```toit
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
  expect loop.snapshot.pv >= 0.0 and loop.snapshot.pv <= 100.0
```

- [ ] **Step 2: Run test, verify it fails**

Run: `toit examples/pid-faceplate/tests/loop_test.toit`
Expected: FAIL — `Loop` not found.

- [ ] **Step 3: Implement `Loop` + `Snapshot`**

`examples/pid-faceplate/loop.toit`:

```toit
// examples/pid-faceplate/loop.toit — the in-process shared object (replaces pubsub).
// A monitor wrapping one PI-Controller + ProcessSim; all tasks touch it via these
// methods, which serializes access. Last-write-wins falls out of the setters.
import pid2.pi-controller show PI-Controller
import .process_sim show ProcessSim

// Immutable view read by the ui/telemetry tasks.
class Snapshot:
  pv         /float
  sp         /float   // active setpoint (post velocity-limit)
  sp-manual  /float   // operator/gateway target
  out        /float
  out-manual /float
  auto       /bool
  kp         /float
  ti         /float
  constructor --.pv --.sp --.sp-manual --.out --.out-manual --.auto --.kp --.ti:

monitor Loop:
  ctrl_ /PI-Controller
  sim_  /ProcessSim
  ti_   /float          // controller exposes kp publicly but not ti; track it here
  out_  /float := 50.0  // last computed output

  constructor --kp/float --ti/float --ks/int --pv/float --k/float --tau/float:
    ctrl_ = PI-Controller --kp=kp --ti=ti --ks=ks
    sim_  = ProcessSim --pv=pv --k=k --tau=tau
    ti_   = ti

  // One control step: PID computes output from current pv, process advances dT seconds.
  tick dT/float -> none:
    out_ = ctrl_.update sim_.pv
    sim_.step out_ dT

  nudge-sp delta/float -> none:
    set-sp ctrl_.sp-manual + delta

  set-sp sp/float -> none:
    v := sp
    if v < 0.0:   v = 0.0
    if v > 100.0: v = 100.0
    ctrl_.sp-manual = v

  nudge-out delta/float -> none:
    v := ctrl_.out-manual + delta
    if v < 0.0:   v = 0.0
    if v > 100.0: v = 100.0
    ctrl_.out-manual = v

  toggle-auto -> none:
    ctrl_.auto = not ctrl_.auto

  set-tuning kp/float ti/float -> none:
    ctrl_.tune --kp=kp --ti=ti --ks=ctrl_.ks
    ti_ = ti

  snapshot -> Snapshot:
    return Snapshot
        --pv=sim_.pv --sp=ctrl_.sp --sp-manual=ctrl_.sp-manual
        --out=out_ --out-manual=ctrl_.out-manual --auto=ctrl_.auto
        --kp=ctrl_.kp --ti=ti_
```

- [ ] **Step 4: Run test, verify it passes**

Run: `toit examples/pid-faceplate/tests/loop_test.toit`
Expected: PASS. If the `200.repeat: loop.tick` block leaves pv pinned at a rail (diverging), flip the constructor `ks` sign (direct vs reverse action) — the convergence test is what pins it. Update Task 4's default `ks` to match.

- [ ] **Step 5: Commit**

```bash
git add examples/pid-faceplate/loop.toit examples/pid-faceplate/tests/loop_test.toit
git commit -m "feat(pid-faceplate): Loop monitor + Snapshot (host-tested)"
```

---

### Task 4: Closed-loop convergence test (pins ks + dT)

**Files:**
- Test: `examples/pid-faceplate/tests/loop_test.toit` (add a test)

- [ ] **Step 1: Add the convergence test**

Append to `examples/pid-faceplate/tests/loop_test.toit` `main`:

```toit
  // Closed loop in auto converges pv to the setpoint.
  conv := Loop --kp=2.0 --ti=5.0 --ks=1 --pv=20.0 --k=1.0 --tau=8.0
  conv.set-sp 70.0
  // 60 s of simulated time at dT=0.25s.
  240.repeat: conv.tick 0.25
  expect (conv.snapshot.pv - 70.0).abs < 2.0
```

- [ ] **Step 2: Run, verify pass (flip ks if needed)**

Run: `toit examples/pid-faceplate/tests/loop_test.toit`
Expected: PASS — pv settles within 2.0 of 70. If it diverges/oscillates, set `ks=-1` here and in Task 3's test/usage; re-run. Record the working `ks` value — `main` (Task 9) uses it.

- [ ] **Step 3: Commit**

```bash
git add examples/pid-faceplate/tests/loop_test.toit
git commit -m "test(pid-faceplate): closed-loop convergence (pins ks + dT=0.25s)"
```

---

## Phase 2 — Faceplate UI

### Task 5: Faceplate geometry (value→pixel, pure)

**Files:**
- Create: `examples/pid-faceplate/faceplate.toit`
- Test: `examples/pid-faceplate/tests/faceplate_test.toit`

The faceplate is a 160×240 region. The vertical 0–100 bar maps value→y. Define the geometry as pure functions so they're host-testable independent of any display.

Layout constants (within the 160-wide left half): bar at x=`BAR-X`(30) width `BAR-W`(24); scale spans y from `Y-BOTTOM`(220, =value 0) to `Y-TOP`(20, =value 100).

- [ ] **Step 1: Write the failing test**

`examples/pid-faceplate/tests/faceplate_test.toit`:

```toit
import expect show *
import ..faceplate show value-to-y bar-height

main:
  // value 0 -> bottom, 100 -> top, 50 -> middle.
  expect-equals 220 (value-to-y 0.0)
  expect-equals 20  (value-to-y 100.0)
  expect-equals 120 (value-to-y 50.0)
  // bar height grows with value: 0 -> 0px, 100 -> full span (200px).
  expect-equals 0   (bar-height 0.0)
  expect-equals 200 (bar-height 100.0)
  expect-equals 100 (bar-height 50.0)
  // out-of-range clamps.
  expect-equals 20  (value-to-y 150.0)
  expect-equals 220 (value-to-y -10.0)
```

- [ ] **Step 2: Run, verify fail**

Run: `toit examples/pid-faceplate/tests/faceplate_test.toit`
Expected: FAIL — functions not found.

- [ ] **Step 3: Implement geometry (rendering stubbed for now)**

`examples/pid-faceplate/faceplate.toit`:

```toit
// examples/pid-faceplate/faceplate.toit — 160x240 PID faceplate.
// Pure geometry here is host-tested; the draw/update methods (added in Task 7)
// talk to the fw_keyboard display.

Y-TOP    ::= 20    // pixel y of value 100
Y-BOTTOM ::= 220   // pixel y of value 0
SPAN     ::= 200   // Y-BOTTOM - Y-TOP
BAR-X    ::= 30
BAR-W    ::= 24

clamp01_ v/float -> float:
  if v < 0.0:   return 0.0
  if v > 100.0: return 100.0
  return v

// Map a 0-100 value to its pixel y (top=100, bottom=0).
value-to-y value/float -> int:
  v := clamp01_ value
  return (Y-BOTTOM - (SPAN * v / 100.0)).round

// Height in pixels of a bar representing a 0-100 value.
bar-height value/float -> int:
  v := clamp01_ value
  return (SPAN * v / 100.0).round
```

- [ ] **Step 4: Run, verify pass**

Run: `toit examples/pid-faceplate/tests/faceplate_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add examples/pid-faceplate/faceplate.toit examples/pid-faceplate/tests/faceplate_test.toit
git commit -m "feat(pid-faceplate): faceplate geometry value->pixel (host-tested)"
```

---

### Task 6: Display bring-up probe (HARDWARE — pins the drawing API)

**Files:**
- Create: `examples/pid-faceplate/probe_display.toit` (throwaway; deleted at task end)

This confirms which drawing calls the resolved `color_tft`/`pixel_display` expose on this board, anchored on the verified-working `~/workspaceToit/fw_keyboard/examples/a_draw.toit`. Not host-testable — verify on the fwkb.

- [ ] **Step 1: Write the probe**

`examples/pid-faceplate/probe_display.toit` (mirror `a_draw.toit` exactly — copy its imports and drawing calls, then add a rectangle + a line):

```toit
import fw_keyboard show Keyboard-Driver
import font show *
import font.x11_100dpi.sans.sans_10 as sans_10
import pixel_display show *
import pixel_display.true_color show WHITE BLACK get_rgb

main:
  fw := Keyboard-Driver
  fw.on
  tft := fw.display
  sans := Font [sans_10.ASCII]

  tft.background = BLACK
  tft.remove-all
  ctx := tft.context --landscape --color=WHITE --font=sans
  tft.text ctx 10 30 "faceplate probe"
  // Confirm rectangle + line primitives exist with these signatures:
  cyan := get_rgb 0x00 0xFF 0xFF
  tft.filled_rectangle (ctx.with --color=cyan) 30 120 24 100
  tft.line ctx 30 20 30 220
  tft.draw
```

- [ ] **Step 2: Build + flash + observe**

Build the image, deliver it to fwkb via the gateway (`container install` like the soak), or `jag run` directly while bench-connected. Confirm on screen: the text, a cyan filled rectangle, and a vertical line.
- If `tft.context`/`tft.text`/`tft.filled_rectangle`/`tft.line` all work → the faceplate uses this API (Task 7 as written).
- If any call is missing/renamed, record the actual signatures from the compiler error / `a_draw.toit` and adjust Task 7's draw calls accordingly.

- [ ] **Step 3: Record findings, delete the probe**

Note the confirmed drawing API in a one-line comment at the top of `faceplate.toit`. Then:

```bash
rm examples/pid-faceplate/probe_display.toit
```

- [ ] **Step 4: Commit the recorded findings**

```bash
git add examples/pid-faceplate/faceplate.toit
git commit -m "chore(pid-faceplate): confirm display drawing API on fwkb"
```

---

### Task 7: Faceplate rendering

**Files:**
- Modify: `examples/pid-faceplate/faceplate.toit`

Add a `Faceplate` class that draws the static frame once and updates the dynamic elements from a `Snapshot`. Uses the drawing API confirmed in Task 6 (written here in the `a_draw.toit` context style; adjust if Task 6 found different signatures). Port of `controls_experiment/ui_elements.toit::UI_Faceplate`, rescaled to 160×240.

- [ ] **Step 1a: Add imports at the TOP of `faceplate.toit`**

`faceplate.toit` is currently pure (no imports). Insert these as the first lines of the file, above the geometry constants (the display object is passed in, so no fw_keyboard import is needed here):

```toit
import font show Font
import font.x11_100dpi.sans.sans_10 as sans_10
import pixel_display show *
import pixel_display.true_color show WHITE BLACK get_rgb
import .loop show Snapshot
```

- [ ] **Step 1b: Append the color constants and `Faceplate` class to the END of `faceplate.toit`**

```toit
CYAN_  ::= get_rgb 0x00 0xFF 0xFF
GREEN_ ::= get_rgb 0x00 0xFF 0x00
RED_   ::= get_rgb 0xFF 0x00 0x00

class Faceplate:
  display_/any                 // PixelDisplay from fw_keyboard
  ctx_/any := null
  font_/Font
  // dynamic handles (set in draw-frame, updated in update)
  pv-bar_/any := null
  sp-mark_/any := null
  out-bar_/any := null
  am-text_/any := null
  pv-txt_/any := null
  sp-txt_/any := null
  out-txt_/any := null

  constructor --display/any:
    display_ = display
    font_ = Font [sans_10.ASCII]

  // Draw the static frame: outline, scale labels, ticks. Call once.
  draw-frame -> none:
    ctx_ = display_.context --landscape --color=WHITE --font=font_
    display_.line ctx_ BAR-X Y-TOP BAR-X Y-BOTTOM            // axis
    display_.text ctx_ 0 (Y-TOP + 4)        "100"
    display_.text ctx_ 4 ((Y-TOP + Y-BOTTOM) / 2) "50"
    display_.text ctx_ 8 Y-BOTTOM           "0"
    display_.draw

  // Update dynamic elements from a snapshot. Remove-then-redraw the changing parts.
  update s/Snapshot -> none:
    if pv-bar_ != null: display_.remove pv-bar_
    pv-bar_ = display_.filled_rectangle (ctx_.with --color=CYAN_) BAR-X (value-to-y s.pv) BAR-W (bar-height s.pv)

    if sp-mark_ != null: display_.remove sp-mark_
    sp-mark_ = display_.line (ctx_.with --color=GREEN_) (BAR-X - 6) (value-to-y s.sp) (BAR-X) (value-to-y s.sp)

    if out-bar_ != null: display_.remove out-bar_
    out-bar_ = display_.filled_rectangle (ctx_.with --color=GREEN_) (BAR-X + 40) (Y-BOTTOM - 8) ((s.out / 100.0 * 80.0).round) 8

    if am-text_ != null: display_.remove am-text_
    am-text_ = display_.text (ctx_.with --color=(s.auto ? GREEN_ : RED_)) (BAR-X + 40) (Y-TOP + 14) (s.auto ? "AUTO" : "MAN")

    if pv-txt_ != null: display_.remove pv-txt_
    pv-txt_ = display_.text ctx_ (BAR-X + 40) 70  "PV $(%.1f s.pv)"
    if sp-txt_ != null: display_.remove sp-txt_
    sp-txt_ = display_.text ctx_ (BAR-X + 40) 90  "SP $(%.1f s.sp)"
    if out-txt_ != null: display_.remove out-txt_
    out-txt_ = display_.text ctx_ (BAR-X + 40) 110 "OUT $(%.1f s.out)"

    display_.draw
```

- [ ] **Step 2: Compile**

Run: `toit compile -s -o /tmp/pf.snapshot examples/pid-faceplate/faceplate.toit`
Expected: compiles. (Rendering itself is verified on hardware in Task 9's integration step, since it needs the display.)

- [ ] **Step 3: Re-run host tests (geometry unaffected)**

Run: `toit examples/pid-faceplate/tests/faceplate_test.toit`
Expected: PASS (geometry functions unchanged).

- [ ] **Step 4: Commit**

```bash
git add examples/pid-faceplate/faceplate.toit
git commit -m "feat(pid-faceplate): Faceplate frame + dynamic render (port of UI_Faceplate)"
```

---

## Phase 3 — Jog input

### Task 8: Key→action mapping (pure)

**Files:**
- Create: `examples/pid-faceplate/jog.toit`
- Test: `examples/pid-faceplate/tests/jog_test.toit`

Map a BBQ10 key id (on press) to an action string the jog task applies to the `Loop`. Constants from `fw_keyboard`: `KEY_U=0x01, KEY_D=0x02, KEY_L=0x03, KEY_R=0x04, KEY_S=0x05`.

- [ ] **Step 1: Write the failing test**

`examples/pid-faceplate/tests/jog_test.toit`:

```toit
import expect show *
import ..jog show key-to-action

main:
  expect-equals "sp+"   (key-to-action 0x01)  // Up
  expect-equals "sp-"   (key-to-action 0x02)  // Down
  expect-equals "out-"  (key-to-action 0x03)  // Left
  expect-equals "out+"  (key-to-action 0x04)  // Right
  expect-equals "auto"  (key-to-action 0x05)  // Select
  expect-equals "none"  (key-to-action 0x06)  // L1 (unmapped)
```

- [ ] **Step 2: Run, verify fail**

Run: `toit examples/pid-faceplate/tests/jog_test.toit`
Expected: FAIL — `key-to-action` not found.

- [ ] **Step 3: Implement the mapping**

`examples/pid-faceplate/jog.toit`:

```toit
// examples/pid-faceplate/jog.toit — BBQ10 jog/D-pad input.
import monitor show Channel
import fw_keyboard show KeyEvent
import .loop show Loop

// Pure: map a key id (KEY_U/D/L/R/S) to an action token. "none" = unmapped.
key-to-action id/int -> string:
  if id == 0x01: return "sp+"
  if id == 0x02: return "sp-"
  if id == 0x03: return "out-"
  if id == 0x04: return "out+"
  if id == 0x05: return "auto"
  return "none"

// Apply one action to the loop. SP_STEP / OUT_STEP are the per-press increments.
SP-STEP  ::= 1.0
OUT-STEP ::= 1.0
apply-action loop/Loop action/string -> none:
  if action == "sp+":  loop.nudge-sp SP-STEP
  if action == "sp-":  loop.nudge-sp -SP-STEP
  if action == "out+": loop.nudge-out OUT-STEP
  if action == "out-": loop.nudge-out -OUT-STEP
  if action == "auto": loop.toggle-auto

// The jog task: drain KeyEvents from the keyboard channel, act on presses (state 0x01).
jog-task loop/Loop channel/Channel -> none:
  while true:
    event := channel.receive
    if event is KeyEvent:
      ke := event as KeyEvent
      if ke.state == 0x01:  // KEY_PRESS
        apply-action loop (key-to-action ke.id)
```

- [ ] **Step 4: Run, verify pass**

Run: `toit examples/pid-faceplate/tests/jog_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add examples/pid-faceplate/jog.toit examples/pid-faceplate/tests/jog_test.toit
git commit -m "feat(pid-faceplate): jog key->action mapping + jog task (mapping host-tested)"
```

---

## Phase 4 — Gateway integration

### Task 9: Wire main (control + ui + jog tasks) — first on-device run

**Files:**
- Modify: `examples/pid-faceplate/pid_faceplate.toit`

Brings P1–P3 together on hardware: build the `Loop`, init the display + keyboard, spawn control/ui/jog tasks. (Telemetry/config added in Tasks 11–12.)

- [ ] **Step 1: Write `main`**

`examples/pid-faceplate/pid_faceplate.toit`:

```toit
// examples/pid-faceplate/pid_faceplate.toit — PID faceplate example.
// Always-on run-loop payload: control + ui + jog tasks share one Loop monitor.
import monitor show Channel
import fw_keyboard show Keyboard-Driver
import .loop show Loop
import .faceplate show Faceplate
import .jog show jog-task

DT       ::= 0.25   // control period, seconds (pinned by the convergence test)
UI-MS    ::= 200
KS       ::= 1      // direct/reverse — set to the value Task 4 verified converges

main:
  loop := Loop --kp=2.0 --ti=5.0 --ks=KS --pv=20.0 --k=1.0 --tau=8.0

  fw := Keyboard-Driver
  fw.on
  faceplate := Faceplate --display=fw.display
  faceplate.draw-frame

  // jog: keyboard events -> channel -> jog-task.
  key-chan := Channel 16
  fw.keyboard.key_events_to key-chan
  task:: jog-task loop key-chan

  // control loop at fixed DT.
  task::
    while true:
      loop.tick DT
      sleep --ms=(DT * 1000).round

  // ui redraw.
  task::
    while true:
      faceplate.update loop.snapshot
      sleep --ms=UI-MS

  // keep main alive.
  while true: sleep --ms=10_000
```

- [ ] **Step 2: Compile**

Run: `toit compile -s -o /tmp/pf.snapshot examples/pid-faceplate/pid_faceplate.toit`
Expected: compiles clean.

- [ ] **Step 3: On-device integration check**

Build the image (`toit tool snapshot-to-image -m32 --format=binary`), install on fwkb as `run-loop` + always-on via the gateway (as in the vin soak), or `jag run` on the bench. Verify on screen: the faceplate frame, PV bar rising toward SP, and that the jog Up/Down moves SP, Select toggles AUTO/MAN, Left/Right moves output in MAN. This is hardware-verified (no host test for display/input).

- [ ] **Step 4: Commit**

```bash
git add examples/pid-faceplate/pid_faceplate.toit
git commit -m "feat(pid-faceplate): wire control+ui+jog tasks; on-device loop runs"
```

---

### Task 10: ConfigTracker (edge-detect, pure)

**Files:**
- Create: `examples/pid-faceplate/gateway.toit`
- Test: `examples/pid-faceplate/tests/gateway_test.toit`

`ConfigTracker` remembers the last value seen per key and reports whether a polled value is a *change* — this is what makes gateway config edge-triggered (so it won't re-apply and clobber the operator between gateway writes).

- [ ] **Step 1: Write the failing test**

`examples/pid-faceplate/tests/gateway_test.toit`:

```toit
import expect show *
import ..gateway show ConfigTracker

main:
  t := ConfigTracker
  // First sight of a non-null value is a change.
  expect-equals true  (t.changed? "kp" 2.0)
  // Same value again is NOT a change.
  expect-equals false (t.changed? "kp" 2.0)
  // New value is a change.
  expect-equals true  (t.changed? "kp" 3.0)
  // null (key absent at gateway) is never a change.
  expect-equals false (t.changed? "ti" null)
  // Independent keys tracked separately.
  expect-equals true  (t.changed? "ti" 5.0)
  expect-equals false (t.changed? "ti" 5.0)
```

- [ ] **Step 2: Run, verify fail**

Run: `toit examples/pid-faceplate/tests/gateway_test.toit`
Expected: FAIL — `ConfigTracker` not found.

- [ ] **Step 3: Implement `ConfigTracker`**

`examples/pid-faceplate/gateway.toit`:

```toit
// examples/pid-faceplate/gateway.toit — porta integration: edge-triggered config-down
// and telemetry-up. ConfigTracker is pure + host-tested; the task loops are below.
import nodus.control_service show ControlServiceClient
import nodus.telemetry_service show TelemetryServiceClient
import .loop show Loop

APP ::= "pid-faceplate"

// Tracks last-seen value per key; changed? is true only when a non-null value differs.
class ConfigTracker:
  seen_ /Map := {:}

  changed? key/string value/any -> bool:
    if value == null: return false
    if seen_.contains key and seen_[key] == value: return false
    seen_[key] = value
    return true
```

- [ ] **Step 4: Run, verify pass**

Run: `toit examples/pid-faceplate/tests/gateway_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add examples/pid-faceplate/gateway.toit examples/pid-faceplate/tests/gateway_test.toit
git commit -m "feat(pid-faceplate): ConfigTracker edge-detect (host-tested)"
```

---

### Task 11: Telemetry task

**Files:**
- Modify: `examples/pid-faceplate/gateway.toit`

- [ ] **Step 1: Add the telemetry task**

Append to `examples/pid-faceplate/gateway.toit`:

```toit
// Report pv/sp/out (floats) + auto every period. Best-effort: a closed/absent
// service must not kill the loop. Requires `device set-console on` to forward.
telemetry-task loop/Loop --period-ms/int=5000 -> none:
  tel := TelemetryServiceClient
  tel.open
  while true:
    s := loop.snapshot
    catch --trace:
      tel.report "pv"  s.pv
      tel.report "sp"  s.sp
      tel.report "out" s.out
      tel.report "auto" s.auto
    sleep --ms=period-ms
```

- [ ] **Step 2: Compile**

Run: `toit compile -s -o /tmp/pf.snapshot examples/pid-faceplate/gateway.toit`
Expected: compiles clean.

- [ ] **Step 3: Commit**

```bash
git add examples/pid-faceplate/gateway.toit
git commit -m "feat(pid-faceplate): telemetry-up task (pv/sp/out/auto)"
```

---

### Task 12: Config task + wire into main

**Files:**
- Modify: `examples/pid-faceplate/gateway.toit`
- Modify: `examples/pid-faceplate/pid_faceplate.toit`

- [ ] **Step 1: Add the config task**

Append to `examples/pid-faceplate/gateway.toit`:

```toit
// Poll ControlService; apply kp/ti/sp ONLY when a value changes (edge-triggered),
// so the gateway never re-clobbers the operator between its own writes. kp and ti
// are applied together via set-tuning, so re-read both when either changes.
config-task loop/Loop --period-ms/int=5000 -> none:
  ctrl := ControlServiceClient
  ctrl.open
  tracker := ConfigTracker
  while true:
    kp := ctrl.get APP "kp"
    ti := ctrl.get APP "ti"
    sp := ctrl.get APP "sp"
    if (tracker.changed? "kp" kp) or (tracker.changed? "ti" ti):
      use-kp := kp != null ? (kp.to-float) : loop.snapshot.kp
      use-ti := ti != null ? (ti.to-float) : loop.snapshot.ti
      loop.set-tuning use-kp use-ti
    if tracker.changed? "sp" sp:
      loop.set-sp sp.to-float
    sleep --ms=period-ms
```

- [ ] **Step 2: Spawn both tasks in main**

In `examples/pid-faceplate/pid_faceplate.toit`, add the import and spawn the tasks before the final keep-alive loop:

```toit
import .gateway show telemetry-task config-task
```

```toit
  task:: telemetry-task loop
  task:: config-task loop
```

- [ ] **Step 3: Compile**

Run: `toit compile -s -o /tmp/pf.snapshot examples/pid-faceplate/pid_faceplate.toit`
Expected: compiles clean.

- [ ] **Step 4: Re-run ALL host tests**

Run: `for f in examples/pid-faceplate/tests/*_test.toit; do toit "$f"; done`
Expected: all PASS (process_sim, loop, faceplate, jog, gateway).

- [ ] **Step 5: Commit**

```bash
git add examples/pid-faceplate/gateway.toit examples/pid-faceplate/pid_faceplate.toit
git commit -m "feat(pid-faceplate): edge-triggered config-down task; wire telemetry+config into main"
```

---

### Task 13: End-to-end on-device verification

**Files:** none (verification + README)

- [ ] **Step 1: Deploy to fwkb via the gateway**

From the porta gateway (soak server): build the vin-style image, `container install pid-faceplate <image> -d fwkb --lifecycle run-loop --trigger boot`, `device set-power-mode always-on -d fwkb`, `device set-console on -d fwkb`.

- [ ] **Step 2: Verify the full loop end-to-end**

- Faceplate renders; PV converges to SP in AUTO.
- Jog: Up/Down moves SP; Select toggles AUTO/MAN; Left/Right moves output in MAN.
- Telemetry: `query_telemetry` (MCP) / node detail page shows `pv`, `sp`, `out` updating.
- Config down: `device set pid-faceplate sp 80` moves the live setpoint; `device set pid-faceplate kp 3` retunes. Confirm an operator jog of SP between gateway writes is NOT reverted (edge-trigger behavior).

- [ ] **Step 3: Write a short README**

`examples/pid-faceplate/README.md`: what it is, the jog mapping table, the gateway keys (`kp`/`ti`/`sp`), the `set-console on` + always-on requirements, and the build/install commands.

- [ ] **Step 4: Commit**

```bash
git add examples/pid-faceplate/README.md
git commit -m "docs(pid-faceplate): README — controls, gateway keys, install"
```

---

## Self-Review Notes

- **Spec coverage:** §3 deps → T1; §4.1 Loop → T3; §4.2 control/ui/jog/telemetry/config tasks → T9/T11/T12; §4.3 process_sim → T2; §5 faceplate → T5–T7; §6 jog → T8/T9; §7.1 telemetry → T11; §7.2/§7.3 edge-triggered config + last-write-wins → T10/T12; §8 error handling → best-effort `catch` in T11/T12, never-die loop in T9; §9 testing → host tests T2/T3/T5/T8/T10, on-device T6/T9/T13; §10 phasing → P1–P4.
- **Hardware tasks** (T6, T9 step 3, T13) are verify-on-device, not host TDD — this matches the project's hardware-in-the-loop practice (soak, vin). The drawing API in T7 is anchored on the real `a_draw.toit` example and confirmed by the T6 probe before use.
- **Open value pinned during execution:** `ks` (direct/reverse action) is determined by the T4 convergence test and propagated to T9's `KS` constant.
