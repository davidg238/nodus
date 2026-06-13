// Copyright (c) 2026 Ekorau LLC

// device/wake_arm.toit — pure decision for the single ext1 deep-sleep wake arming. The
// supervisor reads each declared wake pin's current level on device and calls this to
// decide the one ext1 mode + mask; esp32.enable-external-wakeup stays on-device.

/**
The resolved ext1 wake arming for one sleep: a $mask of RTC GPIOs and the $on-any-high
  flag passed to esp32.enable-external-wakeup (true => ANY_HIGH / wake when any masked pin
  goes high; false => ALL_LOW / wake when all masked pins are low).
*/
class WakeArm:
  mask/int
  on-any-high/bool
  constructor --.mask --.on-any-high:

  operator == other -> bool:
    if other is not WakeArm: return false
    o := other as WakeArm
    return mask == o.mask and on-any-high == o.on-any-high

  hash-code -> int: return mask * 2 + (on-any-high ? 1 : 0)
  stringify -> string: return "WakeArm(mask=0x$(%x mask) on-any-high=$on-any-high)"

/**
Resolves the single ext1 wake to arm for this sleep from the declared trigger pins and
  their current levels. Returns null when nothing is armable.

A pin declared with BOTH gpio-high and gpio-low is a "wake on change" pin: arm the OPPOSITE
  of its current level ($levels[pin], default 0) so the next edge (either direction) wakes
  the node. A high-only pin always arms wake-on-high; a low-only pin arms wake-on-low. ext1
  is single-mode per sleep (one global ANY_HIGH or ALL_LOW), so this throws if the resolved
  set needs both directions at once — unreachable with a single both-edge pin (the door's
  case), where exactly one edge is armed per sleep.

$high-pins / $low-pins are the gpio-high / gpio-low pin lists (as parsed by Triggers).
*/
resolve-wake-arm --high-pins/List --low-pins/List --levels/Map -> WakeArm?:
  high-set := {}
  high-pins.do: high-set.add it
  low-set := {}
  low-pins.do: low-set.add it
  all := {}
  high-pins.do: all.add it
  low-pins.do: all.add it

  wake-high := {}    // pins to arm wake-on-high
  wake-low := {}     // pins to arm wake-on-low
  all.do: | pin/int |
    both := (high-set.contains pin) and (low-set.contains pin)
    if both:
      level := levels.get pin --if-absent=: 0
      if level == 0: wake-high.add pin     // currently low -> wake on the rising edge
      else: wake-low.add pin               // currently high -> wake on the falling edge
    else if high-set.contains pin:
      wake-high.add pin
    else:
      wake-low.add pin

  if wake-high.is-empty and wake-low.is-empty: return null
  if not wake-high.is-empty and not wake-low.is-empty:
    throw "ext1 cannot arm both edges in one sleep"
  on-any-high := not wake-high.is-empty
  mask := 0
  (on-any-high ? wake-high : wake-low).do: mask |= 1 << it
  return WakeArm --mask=mask --on-any-high=on-any-high
