// Copyright (c) 2026 Ekorau LLC

// tests/trace_service_test.toit
import expect show *
import encoding.base64
import log.level show FATAL-LEVEL
import nodus.log_ring show LogRing
import nodus.trace_service show TraceServiceProvider

// A ring whose add always throws, to prove the forwarding path never swallows
// a trace: handle-trace must still return the original message.
class ThrowingRing extends LogRing:
  constructor: super --cap=8
  add entry/Map -> none: throw "RING_FAIL"

main:
  ring := LogRing --cap=8
  provider := TraceServiceProvider ring
  msg := #[0x01, 0x02, 0x03, 0xff]

  ret := provider.handle-trace msg
  expect-identical msg ret                       // returns the SAME bytes (serial intact)

  out := ring.drain
  expect-equals 1 out.size                        // exactly one panic entry buffered
  expect-equals FATAL-LEVEL out[0]["level"]
  expect-equals true out[0]["panic"]
  expect-equals (base64.encode msg) out[0]["message"]  // base64 of the raw bytes

  // NOTE: the next block intentionally triggers catch --trace, so the suite prints
  // a RING_FAIL exception trace below. That is expected output, not a test failure.
  tp := TraceServiceProvider (ThrowingRing)
  expect-identical msg (tp.handle-trace msg)

  print "trace service OK"
