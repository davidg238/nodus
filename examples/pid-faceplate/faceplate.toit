// examples/pid-faceplate/faceplate.toit — 160x240 PID faceplate.
// Pure geometry (value-to-y/bar-height) is host-tested; the Faceplate class draws on
// the fw_keyboard display. Uses the pixel_display 2.x Element API: persistent Div/Label
// elements are added once in draw-frame, then mutated in update (text=/color=/y=/h=/w=)
// and re-rendered with display.draw. Colors are 0xRRGGBB ints (get-rgb/WHITE).
import font show Font
import font_x11_adobe.sans_10 as sans_10
import pixel-display show *
import pixel-display.true-color show WHITE get-rgb
import .loop show Snapshot

Y-TOP    ::= 20    // pixel y of value 100
Y-BOTTOM ::= 220   // pixel y of value 0
SPAN     ::= 200   // Y-BOTTOM - Y-TOP
BAR-X    ::= 30
BAR-W    ::= 24
// Per-draw true-color strip canvas budget (pixel_display default is 6000). Small + fixed so
// every redraw allocates small external ByteArrays of similar size — the malloc heap then
// recycles freed strips instead of fragmenting (the OOM cause on a no-PSRAM ESP32).
MAX-PATCH-SIZE ::= 600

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

CYAN_  ::= get-rgb 0x00 0xFF 0xFF
GREEN_ ::= get-rgb 0x00 0xFF 0x00
RED_   ::= get-rgb 0xFF 0x00 0x00

class Faceplate:
  display_/PixelDisplay
  font_/Font
  // Dynamic elements, created in draw-frame and mutated in update.
  pv-bar_/Div?    := null
  sp-mark_/Div?   := null
  out-bar_/Div?   := null
  am-text_/Label? := null
  pv-txt_/Label?  := null
  sp-txt_/Label?  := null
  out-txt_/Label? := null
  // Last displayed values (rounded to whole units) so update only touches an element when its
  // shown value actually changes. Mutating an element marks it dirty, and every dirty element
  // is re-rendered into a fresh strip canvas on the next draw — unconditional per-frame
  // setters churned the heap to OOM, so the gate is deliberately coarse.
  pv-key_/int   := -1     // value rounded to the nearest whole unit; -1 forces the first draw.
  sp-key_/int   := -1
  out-key_/int  := -1
  auto_/bool?   := null

  constructor --display/PixelDisplay:
    display_ = display
    font_ = Font [sans_10.ASCII]

  // Draw the static frame (axis + scale labels) and create the dynamic elements.
  // Call once before the first update.
  draw-frame -> none:
    // OOM mitigation (classic no-PSRAM ESP32): cap the per-draw strip canvas small so the
    // true-color render allocates small, near-uniform-height external ByteArrays. The default
    // (6000) lets a narrow dirty rect grow a tall strip; large/variable strip canvases churn
    // and fragment the malloc heap until the supervisor's poll can't find a contiguous block.
    // Smaller = lower peak + less fragmentation (more, smaller strips per draw). Tunable.
    display_.max-patch-size = MAX-PATCH-SIZE
    display_.background = 0x000000
    display_.remove-all
    // Vertical axis as a 1px-wide div.
    display_.add (Div --x=BAR-X --y=Y-TOP --w=1 --h=SPAN --background=WHITE)
    // Scale labels.
    display_.add (Label --x=0 --y=(Y-TOP + 4)            --color=WHITE --font=font_ --text="100")
    display_.add (Label --x=4 --y=((Y-TOP + Y-BOTTOM) / 2) --color=WHITE --font=font_ --text="50")
    display_.add (Label --x=8 --y=Y-BOTTOM               --color=WHITE --font=font_ --text="0")

    // Dynamic elements (initial geometry; update mutates them in place).
    pv-bar_  = Div --x=BAR-X --y=Y-TOP --w=BAR-W --h=0 --background=CYAN_
    sp-mark_ = Div --x=(BAR-X - 6) --y=Y-TOP --w=6 --h=2 --background=GREEN_
    out-bar_ = Div --x=(BAR-X + 40) --y=(Y-BOTTOM - 8) --w=0 --h=8 --background=GREEN_
    am-text_ = Label --x=(BAR-X + 40) --y=(Y-TOP + 14) --color=GREEN_ --font=font_ --text="AUTO"
    pv-txt_  = Label --x=(BAR-X + 40) --y=70  --color=WHITE --font=font_ --text="PV"
    sp-txt_  = Label --x=(BAR-X + 40) --y=90  --color=WHITE --font=font_ --text="SP"
    out-txt_ = Label --x=(BAR-X + 40) --y=110 --color=WHITE --font=font_ --text="OUT"
    display_.add pv-bar_
    display_.add sp-mark_
    display_.add out-bar_
    display_.add am-text_
    display_.add pv-txt_
    display_.add sp-txt_
    display_.add out-txt_

    display_.draw

  // Update dynamic elements from a snapshot, then re-render — but only the parts whose
  // displayed value changed (gated to whole units, ~2 px on the 0-100 axis), and only draw at
  // all if something moved. A settled loop redraws nothing, so no strip canvases are
  // allocated. The whole-unit gate (was 0.1) cuts redraws ~10x through the convergence
  // transient — the window where the malloc heap fragments to OOM on a no-PSRAM ESP32.
  update s/Snapshot -> none:
    dirty := false

    pv-key := s.pv.round
    if pv-key != pv-key_:
      pv-key_ = pv-key
      pv-bar_.y = value-to-y s.pv      // PV bar grows from its top edge down.
      pv-bar_.h = bar-height s.pv
      pv-txt_.text = "PV $(%.1f s.pv)"
      dirty = true

    sp-key := s.sp.round
    if sp-key != sp-key_:
      sp-key_ = sp-key
      sp-mark_.y = value-to-y s.sp     // SP marker tracks the setpoint along the axis.
      sp-txt_.text = "SP $(%.1f s.sp)"
      dirty = true

    out-key := s.out.round
    if out-key != out-key_:
      out-key_ = out-key
      out-bar_.w = (s.out / 100.0 * 80.0).round   // OUT bar width scales 0-100 -> 0-80 px.
      out-txt_.text = "OUT $(%.1f s.out)"
      dirty = true

    if s.auto != auto_:
      auto_ = s.auto
      am-text_.text = s.auto ? "AUTO" : "MAN"
      am-text_.color = s.auto ? GREEN_ : RED_
      dirty = true

    if dirty: display_.draw
