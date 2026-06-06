// device/telemetry_codec.toit — encodes telemetry entries as JSONL (one entry per
// line) for the data?id= WRQ. JSONL keeps the device side streaming (encode one
// entry at a time) and the gateway side bounded (decode + insert one line at a time).
import encoding.json
import io.buffer show Buffer
import log.level show level-name

/** Encodes $entries (each a Map) as JSONL: json.encode each, newline-separated. */
build-data-body entries/List -> ByteArray:
  buf := Buffer
  entries.do: | e/Map |
    buf.write (json.encode e)
    buf.write "\n"
  return buf.bytes

/**
Maps the three rings' native drained entries to the legacy porta wire shapes,
  preserving byte-compatibility for sub-spec (a): prints and leveled logs both
  become {"kind":"log","text":...} (log level folded into the text), panics
  become {"kind":"panic","text":<base64>}, and metrics become
  {"kind":"metric","name":...,"value":...}. Dropped-count markers from any ring
  surface as {"kind":"log"} lines.
*/
wire-entries --print/List --log/List --metric/List -> List:
  out := []
  print.do: | e/Map | out.add {"kind": "log", "text": e["text"]}
  log.do: | e/Map |
    if e.get "panic": out.add {"kind": "panic", "text": e["message"]}
    else if e.get "dropped": out.add {"kind": "log", "text": e["message"]}
    else:
      lvl := level-name e["level"]
      msg := e["message"]
      out.add {"kind": "log", "text": "$lvl: $msg"}
  metric.do: | e/Map |
    if e.get "dropped": out.add {"kind": "log", "text": "telemetry: dropped $e["dropped"]"}
    else: out.add {"kind": "metric", "name": e["name"], "value": e["value"]}
  return out
