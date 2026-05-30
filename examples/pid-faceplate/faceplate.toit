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
