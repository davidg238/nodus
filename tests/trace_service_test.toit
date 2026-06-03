// tests/trace_service_test.toit
import expect show *
import encoding.base64
import nodus.telemetry_buffer show TelemetryBuffer
import nodus.trace_service show TraceServiceProvider

// A buffer whose add always throws, to prove the forwarding path never swallows
// a trace: handle-trace must still return the original message.
class ThrowingBuffer extends TelemetryBuffer:
  constructor: super --cap=8
  add entry/Map -> none: throw "BUFFER_FAIL"

main:
  buf := TelemetryBuffer --cap=8
  provider := TraceServiceProvider buf
  msg := #[0x01, 0x02, 0x03, 0xff]

  ret := provider.handle-trace msg
  expect-identical msg ret                       // returns the SAME bytes (serial intact)

  out := buf.drain
  expect-equals 1 out.size                        // exactly one panic entry buffered
  expect-equals "panic" out[0]["kind"]
  expect-equals (base64.encode msg) out[0]["text"]  // base64 of the raw bytes

  // NOTE: the next block intentionally triggers catch --trace, so the suite prints
  // a BUFFER_FAIL exception trace below. That is expected output, not a test failure.
  // Forwarding failure must not swallow the trace: still returns the message.
  tp := TraceServiceProvider (ThrowingBuffer)
  expect-identical msg (tp.handle-trace msg)

  print "trace service OK"
