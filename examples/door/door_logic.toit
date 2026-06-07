// examples/door/door_logic.toit — pure door logic: reed level->state mapping and the wake
// push-decision state machine (Task 7). No hardware here; door.toit injects the readings.

STATE-OPEN ::= "open"
STATE-CLOSED ::= "closed"

/**
Maps a debounced pin $level (0/1) to the logical door state, honoring the reed wiring. A
  normally-open (NO) reed closes its contact when the magnet is near (door CLOSED), pulling
  an active-low input low; so for $reed-no, level 0 => closed and level 1 => open. A
  normally-closed (NC) reed inverts that.
*/
level-to-state level/int --reed-no/bool -> string:
  closed-level := reed-no ? 0 : 1
  return level == closed-level ? STATE-CLOSED : STATE-OPEN
