// src/trace_service.toit — forwards uncaught payload exceptions ("panics") as
// telemetry. Registered in the supervisor's remoting process; the Toit system
// routes every process's trace here. Per porta's PANIC-REPORTING.md: emit one
// {"kind":"panic","text":<base64 raw trace bytes>} entry and return the message
// so the system's built-in handler still prints the trace to serial.
import system.services
import system.api.trace show TraceService
import encoding.base64
import .telemetry_buffer show TelemetryBuffer

class TraceServiceProvider extends services.ServiceProvider
    implements TraceService services.ServiceHandler:
  buffer_/TelemetryBuffer
  constructor .buffer_:
    super "porta/trace" --major=0 --minor=2
    provides TraceService.SELECTOR --handler=this

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == TraceService.HANDLE-TRACE-INDEX: return handle-trace arguments
    unreachable

  /** Buffers the trace as a panic entry, then returns $message (never null) so the
      system still prints it to serial; returning null would suppress that. The
      nullable return type matches the $TraceService interface. Forwarding failures
      are traced but never propagate. */
  handle-trace message/ByteArray -> ByteArray?:
    catch --trace:
      buffer_.add {"kind": "panic", "text": base64.encode message}
    return message
