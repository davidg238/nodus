// examples/door/door_logic_test.toit
import expect show *
import .door_logic show STATE-OPEN STATE-CLOSED level-to-state decide-push PushDecision

main:
  // Normally-open reed (and the active-low GPIO0 button): level 0 = closed, 1 = open.
  expect-equals STATE-CLOSED (level-to-state 0 --reed-no=true)
  expect-equals STATE-OPEN   (level-to-state 1 --reed-no=true)
  // Normally-closed reed inverts.
  expect-equals STATE-OPEN   (level-to-state 0 --reed-no=false)
  expect-equals STATE-CLOSED (level-to-state 1 --reed-no=false)
  // --- decide-push: the wake push-decision state machine (spec §3). ---

  // OPEN edge wake, no pending close -> push open now (live, no ts → gateway stamps), no queue.
  o := decide-push --state=STATE-OPEN --pending=null --keep-alive=false --now=100
  expect-equals 1 o.rows.size
  expect-equals "door" o.rows[0]["name"]
  expect-equals 1 o.rows[0]["value"]
  expect-not (o.rows[0].contains "ts")         // live row omits ts
  expect-null o.queue

  // OPEN edge wake WITH a pending close -> deferred close first (its ts), then open; queue cleared.
  pend := {"state": STATE-CLOSED, "event_ts": 50}
  o2 := decide-push --state=STATE-OPEN --pending=pend --keep-alive=false --now=100
  expect-equals 2 o2.rows.size
  expect-equals 0 o2.rows[0]["value"]
  expect-equals 50 o2.rows[0]["ts"]            // deferred close keeps its true earlier time
  expect-equals 1 o2.rows[1]["value"]
  expect-not (o2.rows[1].contains "ts")        // the live open is ingest-stamped
  expect-null o2.queue

  // Standalone CLOSE edge wake -> push NOTHING, queue the close (no radio falls out of this).
  c := decide-push --state=STATE-CLOSED --pending=null --keep-alive=false --now=200
  expect-equals 0 c.rows.size
  expect-equals STATE-CLOSED c.queue["state"]
  expect-equals 200 c.queue["event_ts"]

  // Keep-alive (timer/cold) wake while CLOSED, with a pending close -> flush both, clear queue.
  ka := decide-push --state=STATE-CLOSED --pending=pend --keep-alive=true --now=300
  expect-equals 2 ka.rows.size
  expect-equals 0 ka.rows[0]["value"]
  expect-equals 50 ka.rows[0]["ts"]            // deferred close keeps its true earlier time
  expect-equals 0 ka.rows[1]["value"]
  expect-not (ka.rows[1].contains "ts")        // the live closed report is ingest-stamped
  expect-null ka.queue

  // Battery threads onto the live row and into the queued record.
  b := decide-push --state=STATE-OPEN --pending=null --keep-alive=false --now=400 --battery=3.7
  expect-equals 2 b.rows.size
  expect-equals "door" b.rows[0]["name"]
  expect-equals "battery" b.rows[1]["name"]
  expect-equals 3.7 b.rows[1]["value"]
  bc := decide-push --state=STATE-CLOSED --pending=null --keep-alive=false --now=500 --battery=3.6
  expect-equals 3.6 bc.queue["battery"]

  print "door_logic OK"
