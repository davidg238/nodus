// Copyright (c) 2026 Ekorau LLC

// device/telemetry_codec_test.toit
import expect show *
import encoding.json
import nodus.telemetry_codec show build-data-body wire-entries
import log.level show INFO-LEVEL WARN-LEVEL FATAL-LEVEL

main:
  entries := [
    {"kind": "metric", "name": "pm", "value": 13.0},
    {"kind": "log", "text": "hi"},
  ]
  body := build-data-body entries
  // Body is JSONL: one decodable object per non-empty line, in order.
  lines := body.to-string.split "\n"
  // Trailing newline → a final empty element; filter it.
  decoded := []
  lines.do: | l/string | if l.trim != "": decoded.add (json.decode l.to-byte-array)
  expect-equals 2 decoded.size
  expect-equals "pm" decoded[0]["name"]
  expect-equals "hi" decoded[1]["text"]

  // Empty input → empty body.
  expect-equals 0 (build-data-body []).size

  // Type fidelity across the JSONL round-trip (the gateway infers value_type from
  // the decoded runtime type). Decode each line and check the runtime type.
  typed := build-data-body [
    {"kind": "metric", "name": "i", "value": 7},        // int
    {"kind": "metric", "name": "f", "value": 20.5},     // fractional float
    {"kind": "metric", "name": "w", "value": 13.0},     // whole-number float
    {"kind": "metric", "name": "b", "value": true},     // bool
    {"kind": "metric", "name": "s", "value": "x"},      // string
  ]
  tlines := []
  (typed.to-string.split "\n").do: | l/string | if l.trim != "": tlines.add (json.decode l.to-byte-array)
  expect (tlines[0]["value"] is int)
  expect (tlines[1]["value"] is float)
  expect (tlines[3]["value"] is bool)
  expect-equals "x" tlines[4]["value"]
  expect (tlines[4]["value"] is string)
  expect (tlines[2]["value"] is float)               // whole-number float stays float
  expect-equals 13.0 tlines[2]["value"]
  // wire-entries: each ring's native entries map to the ENRICHED wire shape —
  // prints → kind:"print"; logs → kind:"log" + lowercase level; panics → kind:"panic";
  // metrics → kind:"metric"; dropped markers → kind:"log" level:"warn".
  print-in := [{"ts": 5, "text": "hello"}, {"ts": 0, "text": "print: dropped 2", "dropped": 2}]
  log-in := [
    {"ts": 6, "level": INFO-LEVEL, "message": "info-line", "tags": null},
    {"ts": 7, "level": FATAL-LEVEL, "message": "BASE64", "panic": true},
    {"ts": 0, "level": WARN-LEVEL, "message": "log: dropped 1", "dropped": 1},
  ]
  metric-in := [
    {"ts": 8, "name": "pm25", "value": 13.0},          // event-timed → carries absolute-seconds ts
    {"name": "live", "value": 1},                       // live → no ts (gateway ingest-stamps)
    {"dropped": 3},                                      // drop marker (no ts)
  ]

  w := wire-entries --print=print-in --log=log-in --metric=metric-in
  expect-equals 8 w.size
  expect-equals "print" w[0]["kind"]
  expect-equals "hello" w[0]["text"]
  expect-equals "log" w[1]["kind"]                      // print drop → log/warn line
  expect-equals "warn" w[1]["level"]
  expect (w[1]["text"].contains "dropped 2")
  expect-equals "log" w[2]["kind"]
  expect-equals "info" w[2]["level"]
  expect-equals "info-line" w[2]["text"]
  expect-equals "panic" w[3]["kind"]
  expect-equals "BASE64" w[3]["text"]
  expect-equals "log" w[4]["kind"]
  expect-equals "warn" w[4]["level"]
  expect (w[4]["text"].contains "dropped 1")
  expect-equals "metric" w[5]["kind"]
  expect-equals "pm25" w[5]["name"]
  expect-equals 13.0 w[5]["value"]
  expect-equals 8 w[5]["ts"]                            // event-timed metric carries its ts (seconds)
  expect-equals "metric" w[6]["kind"]
  expect-equals "live" w[6]["name"]
  expect-not (w[6].contains "ts")                       // live metric omits ts → gateway stamps
  expect-equals "log" w[7]["kind"]
  expect-equals "warn" w[7]["level"]
  expect (w[7]["text"].contains "dropped 3")

  print "telemetry codec OK"
