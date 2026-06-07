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
  "value":...}. Dropped-count markers from any ring surface as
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
    if e.get "dropped": out.add {"kind": "log", "level": "warn", "text": "telemetry: dropped $e["dropped"]"}
    else: out.add {"kind": "metric", "name": e["name"], "value": e["value"], "ts": e["ts"]}
  return out
