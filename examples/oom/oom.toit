// Copyright (c) 2026 Ekorau LLC

// Induced OUT-OF-MEMORY panic — exercises `nodus panic` under the most stressful
// failure: heap exhaustion. The payload allocates ~64 KB blocks until its process
// heap is exhausted and the runtime throws ALLOCATION_FAILED. Because the payload
// runs in a separate process from the supervisor, the supervisor's
// TraceServiceProvider + telemetry_buffer should still have the headroom to
// base64-encode the trace and forward it as a kind:"panic" telemetry entry, which
// `nodus monitor` / `nodus panic` then symbolicate via `jag decode`.
//
// Deploy:  nodus run examples/oom/oom.toit -d <node> --lifecycle run-once --trigger boot -v

allocate-forever blocks/List:
  i := 0
  while true:
    blocks.add (ByteArray 64000)  // grows until the heap is exhausted
    i++

main:
  blocks := []
  allocate-forever blocks
