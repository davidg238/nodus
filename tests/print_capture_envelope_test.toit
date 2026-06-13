// Copyright (c) 2026 Ekorau LLC

// tests/print_capture_envelope_test.toit — promotes the gating spike to a checked-in
// test. The supervisor's hub provides the SDK Print/Log services at PREFERRED-STRONGLY
// so other containers' print/log funnel into its rings. Here the MAIN process installs
// the two capture providers and a CHILD process (a stand-in for another container)
// sends a print and a leveled log through explicit Print/Log clients; main drains its
// rings and asserts cross-process capture with the log's level + tags preserved.
//
// Why explicit clients in the child (not vanilla `print`): the SDK's `print`/`log`
// globals cache their routed service client for the life of the process and never
// close it, so a process that uses them never terminates — which would hang CI. The
// child opens and CLOSES explicit clients so it exits cleanly; main never resolves a
// routed client (its status line uses `print_`) and uninstalls its providers, so it
// exits too. The cross-process capture path + structured level/tags are still proven.
import expect show *
import log.level show WARN-LEVEL
import system.api.print show PrintServiceClient
import system.api.log show LogServiceClient
import nodus.print_ring show PrintRing
import nodus.log_ring show LogRing
import nodus.print_service show PrintCaptureProvider
import nodus.log_service show LogCaptureProvider

main:
  prints := PrintRing --cap=16
  logs := LogRing --cap=16
  pp := PrintCaptureProvider prints
  lp := LogCaptureProvider logs
  pp.install
  lp.install

  spawn::
    sleep --ms=100  // let the parent's providers register
    pc := PrintServiceClient
    pc.open
    pc.print "EMIT-hello"
    pc.close
    lc := LogServiceClient
    lc.open
    lc.log WARN-LEVEL "EMIT-warn" null ["k"] ["v"]
    lc.close

  sleep --ms=500  // wait for the child to emit and the capture RPCs to land

  pe := prints.drain
  le := logs.drain
  pp.uninstall
  lp.uninstall

  // Print captured cross-process.
  expect (pe.any: it["text"] == "EMIT-hello")
  // Log captured WITH structure preserved: level + tags, not degraded to a raw print.
  matches := le.filter: (it.get "message") == "EMIT-warn"
  expect-equals 1 matches.size
  warn := matches[0]
  expect-equals WARN-LEVEL warn["level"]
  expect-equals "v" warn["tags"]["k"]

  print_ "print capture envelope OK"
