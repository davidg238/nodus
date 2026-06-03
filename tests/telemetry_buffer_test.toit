// device/telemetry_buffer_test.toit
import expect show *
import nodus.telemetry_buffer show TelemetryBuffer

main:
  buf := TelemetryBuffer --cap=3
  buf.add {"kind": "log", "text": "a"}
  buf.add {"kind": "metric", "name": "pm", "value": 13.0}
  expect-equals 2 buf.size

  // drain returns all entries (oldest first) and empties the buffer.
  out := buf.drain
  expect-equals 2 out.size
  expect-equals "a" out[0]["text"]
  expect-equals 0 buf.size
  expect-equals 0 (buf.drain).size                 // empty drain → no entries

  // Overflow drops the oldest and prepends a dropped-count marker on the next drain.
  4.repeat: | i | buf.add {"kind": "log", "text": "$i"}   // cap=3, so "0" is dropped
  dumped := buf.drain
  expect-equals 4 dumped.size                       // 1 marker + 3 survivors
  expect-equals "log" dumped[0]["kind"]
  expect (dumped[0]["text"].contains "dropped 1")
  expect-equals "1" dumped[1]["text"]               // oldest survivor

  // cap < 1 is rejected.
  expect-throw "INVALID_ARGUMENT": TelemetryBuffer --cap=0

  // cap=1: each add after the first evicts the previous entry.
  b1 := TelemetryBuffer --cap=1
  b1.add {"kind": "log", "text": "x"}
  b1.add {"kind": "log", "text": "y"}   // "x" dropped
  d1 := b1.drain
  expect-equals 2 d1.size               // 1 marker + "y"
  expect (d1[0]["text"].contains "dropped 1")
  expect-equals "y" d1[1]["text"]

  // Drop-resistant: a root-cause panic at the front survives a flood of logs.
  bp := TelemetryBuffer --cap=3
  bp.add {"kind": "panic", "text": "boom"}     // oldest entry, must be protected
  bp.add {"kind": "log", "text": "l1"}
  bp.add {"kind": "log", "text": "l2"}
  bp.add {"kind": "log", "text": "l3"}          // full → evict oldest NON-panic (l1)
  dp := bp.drain
  expect-equals 4 dp.size                        // marker + panic + l2 + l3
  expect (dp[0]["text"].contains "dropped 1")
  expect-equals "panic" dp[1]["kind"]            // panic survived at the front
  expect-equals "boom" dp[1]["text"]
  expect-equals "l2" dp[2]["text"]
  expect-equals "l3" dp[3]["text"]

  // All-panic at capacity: the incoming entry is dropped; the oldest panics stay.
  ap := TelemetryBuffer --cap=2
  ap.add {"kind": "panic", "text": "p1"}
  ap.add {"kind": "panic", "text": "p2"}
  ap.add {"kind": "panic", "text": "p3"}         // full of panics → drop incoming p3
  ap.add {"kind": "log", "text": "late"}         // also dropped (no non-panic to evict)
  da := ap.drain
  expect-equals 3 da.size                         // marker + p1 + p2
  expect (da[0]["text"].contains "dropped 2")
  expect-equals "p1" da[1]["text"]
  expect-equals "p2" da[2]["text"]

  // cap=1 holding a panic: the next add hits the all-panic path and is dropped.
  bp1 := TelemetryBuffer --cap=1
  bp1.add {"kind": "panic", "text": "first"}
  bp1.add {"kind": "log", "text": "second"}   // dropped — the panic is protected
  dbp1 := bp1.drain
  expect-equals 2 dbp1.size                     // marker + the surviving panic
  expect (dbp1[0]["text"].contains "dropped 1")
  expect-equals "panic" dbp1[1]["kind"]
  expect-equals "first" dbp1[1]["text"]

  // Scan evicts the oldest NON-panic even when a panic is buried behind it.
  mix := TelemetryBuffer --cap=3
  mix.add {"kind": "log", "text": "m0"}        // oldest non-panic → the victim
  mix.add {"kind": "panic", "text": "mp"}
  mix.add {"kind": "log", "text": "m2"}
  mix.add {"kind": "log", "text": "m3"}         // full → evict m0, keep panic
  dmix := mix.drain
  expect-equals 4 dmix.size                      // marker + panic + m2 + m3
  expect (dmix[0]["text"].contains "dropped 1")
  expect-equals "panic" dmix[1]["kind"]
  expect-equals "mp" dmix[1]["text"]
  expect-equals "m2" dmix[2]["text"]
  expect-equals "m3" dmix[3]["text"]

  print "telemetry buffer OK"
