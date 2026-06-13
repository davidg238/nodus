// Copyright (c) 2026 Ekorau LLC

// tests/forward_policy_drain_test.toit — policy gate over a real drain hub (in-process).
import expect show *
import nodus.telemetry_buffer show TelemetryBuffer
import nodus.print_ring show PrintRing
import nodus.log_ring show LogRing
import nodus.telemetry_service show TelemetryServiceProvider
import nodus.forward_policy show resolve-forward-policy default-forward-policy should-ship
import log.level show INFO-LEVEL WARN-LEVEL FATAL-LEVEL

main:
  metric := TelemetryBuffer --cap=64
  prints := PrintRing --cap=64
  logs := LogRing --cap=64
  provider := TelemetryServiceProvider --metric=metric --prints=prints --logs=logs

  prints.add {"ts": 1, "text": "a print"}
  logs.add {"ts": 2, "level": INFO-LEVEL,  "message": "an info",  "tags": null}
  logs.add {"ts": 3, "level": WARN-LEVEL,  "message": "a warn",   "tags": null}
  logs.add {"ts": 4, "level": FATAL-LEVEL, "message": "a fatal",  "tags": null}
  logs.add {"ts": 5, "level": FATAL-LEVEL, "message": "B64TRACE", "panic": true}
  provider.report "pm25" 13.0

  // Drain once; the rings are now empty. should-ship is pure, so apply both policies
  // to the same captured list rather than re-seeding/re-draining.
  entries := provider.drain      // enriched wire entries

  // Policy: log on @ warn, telemetry off, print off.
  pol := resolve-forward-policy {"log": {"on": true, "level": "warn"}}
  shipped := entries.filter: should-ship it pol
  kinds := shipped.map: it["kind"]
  // print dropped (off); info dropped (below warn); metric dropped (telemetry off);
  // warn + fatal logs + panic ship.
  expect-not (kinds.contains "print")
  expect-not (kinds.contains "metric")
  texts := shipped.map: it.get "text"
  expect (texts.contains "a warn")
  expect (texts.contains "a fatal")
  expect (texts.contains "B64TRACE")     // panic
  expect-not (texts.contains "an info")

  // All-off default policy: only the must-deliver subset (the fatal log + the panic) survives.
  off := default-forward-policy
  survivors := (entries.filter: should-ship it off).map: it["kind"]
  expect (survivors.contains "panic")
  // Exactly one surviving "log" (the fatal); warn/info are gated off.
  fatal-logs := entries.filter: | e | (should-ship e off) and e["kind"] == "log"
  expect-equals 1 fatal-logs.size
  expect-equals "a fatal" fatal-logs[0]["text"]

  print "forward_policy drain OK"
