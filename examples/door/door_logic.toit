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

/**
The outcome of one wake's push-decision: the metric $rows to push now (each a Map with
  "name" and "value", plus an absolute-seconds "ts" only on a replayed deferred close — live
  rows omit it so the gateway ingest-stamps them; battery is its own row), and the new
  pending-close $queue record
  (null clears it). Radio bring-up is NOT decided here — pushing rows fills the metric ring,
  which the supervisor's flush turns into a single radio session; pushing nothing leaves the
  ring empty so the flush never opens Wi-Fi (the "no radio on a standalone close" power story).
*/
class PushDecision:
  rows/List
  queue/Map?
  constructor --.rows --.queue:

/**
Decides what to push and the new queue for one wake (spec §3), given the debounced $state,
  the $pending close record (or null), whether the radio is up anyway this wake ($keep-alive
  — true for a timer/keep-alive/cold wake, false for a door-edge-only wake), the event
  timestamp $now (absolute seconds since epoch — only used to stamp a queued standalone
  close, since live rows are ingest-stamped by the gateway), and the optional $battery reading.

- OPEN: report any pending close first (with its true earlier ts), then the open; clear queue.
- CLOSED + keep-alive: radio is up, so flush any pending close + report the current closed; clear.
- CLOSED + not keep-alive (standalone close edge): push nothing, queue the close + its ts.
*/
decide-push --state/string --pending/Map? --keep-alive/bool --now/int --battery/float?=null -> PushDecision:
  if state == STATE-OPEN:
    rows := []
    if pending: rows.add-all (deferred-rows_ pending)
    rows.add-all (live-rows_ 1 battery)
    return PushDecision --rows=rows --queue=null
  // CLOSED:
  if keep-alive:
    rows := []
    if pending: rows.add-all (deferred-rows_ pending)
    rows.add-all (live-rows_ 0 battery)
    return PushDecision --rows=rows --queue=null
  // Standalone close edge: queue it, push nothing (the empty ring keeps the radio dark).
  rec := {"state": STATE-CLOSED, "event_ts": now}
  if battery != null: rec["battery"] = battery
  return PushDecision --rows=[] --queue=rec

/**
Metric rows for a live (current-wake) transition: door=$value, plus battery when present. Live
  rows carry no ts — the gateway ingest-stamps them at the report instant, which is within
  seconds of the event (the radio is up this wake anyway).
*/
live-rows_ value/int battery/float? -> List:
  rows := [{"name": "door", "value": value}]
  if battery != null: rows.add {"name": "battery", "value": battery}
  return rows

/** Metric rows replaying a queued close $rec at its true earlier event_ts. */
deferred-rows_ rec/Map -> List:
  rows := [{"name": "door", "value": 0, "ts": rec["event_ts"]}]
  if rec.contains "battery": rows.add {"name": "battery", "value": rec["battery"], "ts": rec["event_ts"]}
  return rows
