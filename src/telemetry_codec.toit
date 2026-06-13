// Copyright (c) 2026 Ekorau LLC

// device/telemetry_codec.toit — encodes telemetry entries as JSONL (one entry per
// line) for the data?id= WRQ. JSONL keeps the device side streaming (encode one
// entry at a time) and the gateway side bounded (decode + insert one line at a time).
import encoding.json
import io.buffer show Buffer
import .forward_policy show level-token

/** Encodes $entries (each a Map) as JSONL: json.encode each, newline-separated. */
build-data-body entries/List -> ByteArray:
  buf := Buffer
  entries.do: | e/Map |
    buf.write (json.encode e)
    buf.write "\n"
  return buf.bytes

/**
Maps the three rings' native drained entries to the enriched porta wire shapes
  (ratified 2026-06-06): prints become {"kind":"print","text":...}; leveled logs
  become {"kind":"log","level":<lowercase token>,"text":...}; panics become
  {"kind":"panic","text":<base64>}; metrics become {"kind":"metric","name":...,
  "value":...} with an optional absolute-seconds "ts" (present only for event-timed
  metrics; live metrics omit it so the gateway ingest-stamps). Dropped-count markers surface as
  {"kind":"log","level":"warn",...} lines. No policy is applied here — the
  supervisor filters the result through forward_policy.should-ship before shipping.
*/
wire-entries --print/List --log/List --metric/List -> List:
  out := []
  print.do: | e/Map |
    if e.get "dropped": out.add {"kind": "log", "level": "warn", "text": e["text"]}
    else: out.add {"kind": "print", "text": e["text"]}
  log.do: | e/Map |
    if e.get "panic": out.add {"kind": "panic", "text": e["message"]}
    else if e.get "dropped": out.add {"kind": "log", "level": "warn", "text": e["message"]}
    else: out.add {"kind": "log", "level": (level-token e["level"]), "text": e["message"]}
  metric.do: | e/Map |
    if e.get "dropped":
      out.add {"kind": "log", "level": "warn", "text": "telemetry: dropped $e["dropped"]"}
    else:
      // A live metric omits ts so the gateway ingest-stamps it (the report instant); an
      // event-timed metric (e.g. a deferred door close replayed on a later wake) carries its
      // true absolute ts in seconds, which the gateway records verbatim.
      m := {"kind": "metric", "name": e["name"], "value": e["value"]}
      if e.contains "ts": m["ts"] = e["ts"]
      out.add m
  return out
