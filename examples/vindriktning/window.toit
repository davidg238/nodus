// Copyright (c) 2026 Ekorau LLC

// examples/vindriktning/window.toit — a bounded most-recent-N sample buffer. The vin
// reader fills it from the (bursty) PM1006; the report task reads the current window.
// Never blocks waiting for exactly N frames — oldest samples drop when full.
class Window:
  cap_/int
  values_/List ::= []
  constructor .cap_:

  add value -> none:
    values_.add value
    if values_.size > cap_: values_.remove --at=0

  size -> int: return values_.size
  values -> List: return values_.copy
