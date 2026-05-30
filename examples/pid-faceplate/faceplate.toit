// examples/pid-faceplate/faceplate.toit — 160x240 PID faceplate.
// Pure geometry (value-to-y/bar-height) is host-tested; the Faceplate class draws on
// the fw_keyboard display. Drawing API confirmed against pixel_display 1.7.1 (the
// version fw.display is) and the verified fw_keyboard examples/a_draw.toit:
// display.context --landscape --color --font; display.text/line/filled_rectangle;
// ctx.with --color=...; display.remove tex; display.draw. true_color: get_rgb/WHITE/BLACK.
import font show Font
import font_x11_adobe.sans_10 as sans_10
import pixel_display show *
import pixel_display.true_color show WHITE BLACK get_rgb
import .loop show Snapshot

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
