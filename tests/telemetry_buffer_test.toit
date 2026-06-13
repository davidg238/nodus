// Copyright (c) 2026 Ekorau LLC

// device/telemetry_buffer_test.toit — the metric ring.
import expect show *
import nodus.telemetry_buffer show TelemetryBuffer

main:
  buf := TelemetryBuffer --cap=3
  buf.add {"ts": 1, "name": "pm", "value": 13.0}
  buf.add {"ts": 2, "name": "n", "value": 7}
  expect-equals 2 buf.size

  out := buf.drain
  expect-equals 2 out.size
  expect-equals "pm" out[0]["name"]
  expect-equals 13.0 out[0]["value"]
  expect (out[0]["value"] is float)
  expect-equals 7 out[1]["value"]
  expect (out[1]["value"] is int)
  expect-equals 0 buf.size
  expect-equals 0 (buf.drain).size

  // Overflow evicts oldest, prepends a dropped marker on drain.
  4.repeat: | i | buf.add {"ts": i, "name": "c", "value": i}   // cap=3 → first dropped
  d := buf.drain
  expect-equals 4 d.size                          // marker + 3 survivors
  expect-equals 1 d[0]["dropped"]
  expect-equals 1 d[1]["value"]                   // oldest survivor (i=1)

  expect-throw "INVALID_ARGUMENT": TelemetryBuffer --cap=0
  print "telemetry buffer OK"
