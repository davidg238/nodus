// Copyright (c) 2026 Ekorau LLC

// device/telemetry_service_test.toit — the drain hub.
import expect show *
import nodus.telemetry_buffer show TelemetryBuffer
import nodus.print_ring show PrintRing
import nodus.log_ring show LogRing
import nodus.telemetry_service show TelemetryServiceProvider

// The provider owns three rings (instances, not serializable Maps) so it cannot
// be exercised across a `spawn` boundary the way the Map-based control test is —
// captured ring instances do not cross processes. The drain hub is pure once
// constructed, so test it directly: seed prints/logs, report metrics, drain.
main:
  metric := TelemetryBuffer --cap=64
  prints := PrintRing --cap=64
  logs := LogRing --cap=64
  provider := TelemetryServiceProvider --metric=metric --prints=prints --logs=logs

  // A direct ring write simulates captured print/log alongside reported metrics.
  prints.add {"ts": 1, "text": "captured-print"}
  logs.add {"ts": 2, "level": 4, "message": "captured-error", "tags": null}

  provider.report "pm" 13.0          // float metric
  provider.report "n" 7              // int metric
  out := provider.drain
  // Order: prints, then logs, then metrics (per wire-entries), now enriched.
  expect-equals 4 out.size
  expect-equals "print" out[0]["kind"]
  expect-equals "captured-print" out[0]["text"]
  expect-equals "log" out[1]["kind"]
  expect-equals "error" out[1]["level"]            // level 4 → "error"
  expect-equals "captured-error" out[1]["text"]
  expect-equals "metric" out[2]["kind"]
  expect-equals 13.0 out[2]["value"]
  expect (out[2]["value"] is float)
  expect-equals 7 out[3]["value"]
  expect (out[3]["value"] is int)
  // A live report (no --timestamp) omits ts so the gateway ingest-stamps it.
  expect-not (out[2].contains "ts")
  expect-not (out[3].contains "ts")
  expect-equals 0 (provider.drain).size

  // --- (c) report --timestamp carries the caller's absolute event time (seconds) onto the wire. ---
  m2 := TelemetryBuffer --cap=8
  p2 := TelemetryServiceProvider --metric=m2 --prints=(PrintRing --cap=4) --logs=(LogRing --cap=4)
  p2.report "door" 0 --timestamp=12345
  w := p2.drain
  expect-equals 1 w.size
  expect-equals "metric" w[0]["kind"]
  expect-equals 12345 w[0]["ts"]
  // Default (no --timestamp) omits ts entirely → gateway ingest-stamps the live event.
  p2.report "door" 1
  w2 := p2.drain
  expect-not (w2[0].contains "ts")
  print "telemetry service OK"
