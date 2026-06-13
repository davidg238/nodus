// Copyright (c) 2026 Ekorau LLC

// src/trace_service.toit — forwards uncaught payload exceptions ("panics") as
// protected FATAL log records. Registered in the supervisor's remoting process;
// the Toit system routes every process's trace here. The drain emits
// {"kind":"panic","text":<base64 raw trace>} (see telemetry_codec.wire-entries)
// and handle-trace returns the message so the system's built-in handler still
// prints the trace to serial.
import system.services
import system.api.trace show TraceService
import encoding.base64
import log.level show FATAL-LEVEL
import .log_ring show LogRing

class TraceServiceProvider extends services.ServiceProvider
    implements TraceService services.ServiceHandler:
  logs_/LogRing
  constructor .logs_:
    super "porta/trace" --major=0 --minor=2
    provides TraceService.SELECTOR --handler=this

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == TraceService.HANDLE-TRACE-INDEX: return handle-trace arguments
    unreachable

  /** Buffers the trace as a protected FATAL panic entry, then returns $message
      (never null) so the system still prints it to serial. Forwarding failures
      are traced but never propagate. */
  handle-trace message/ByteArray -> ByteArray?:
    catch --trace:
      logs_.add {"ts": Time.now.ns-since-epoch, "level": FATAL-LEVEL, "message": base64.encode message, "panic": true}
    return message
