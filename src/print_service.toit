// Copyright (c) 2026 Ekorau LLC

// src/print_service.toit — the supervisor-side capture of the SDK PrintService.
// Installing this at PRIORITY-PREFERRED-STRONGLY makes every container's vanilla
// `print` funnel here; the impl tees to UART via the low-level `print_` (which is
// NOT routed through PrintService, so it is both the write-through tee and the
// recursion break) and enqueues into a PrintRing.
import system.services
import system.api.print show PrintService PrintServiceClient
import .print_ring show PrintRing

export PrintServiceClient

class PrintCaptureProvider extends services.ServiceProvider
    implements PrintService services.ServiceHandler:
  ring_/PrintRing
  constructor .ring_:
    super "porta/print-capture" --major=1 --minor=0
    provides PrintService.SELECTOR --handler=this
        --priority=services.ServiceProvider.PRIORITY-PREFERRED-STRONGLY

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == PrintService.PRINT-INDEX: return print arguments
    unreachable

  /** Tees $message to UART via the low-level print_ (no re-entry) and buffers it. */
  print message/string -> none:
    print_ message
    ring_.add {"ts": Time.now.ns-since-epoch, "text": message}
