// examples/pid-faceplate/jog.toit — BBQ10 jog/D-pad input.
import monitor show Channel
import fw_keyboard.events show KeyEvent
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

// The jog task: drain KeyEvents from the keyboard channel, act on presses (state KEY_PRESS).
// KeyEvent exposes .key (the key id) and .state; read_fifo also yields NonEvent (skipped).
jog-task loop/Loop channel/Channel -> none:
  while true:
    event := channel.receive
    if event is KeyEvent:
      ke := event as KeyEvent
      if ke.state == 0x01:  // KEY_PRESS
        apply-action loop (key-to-action ke.key)
