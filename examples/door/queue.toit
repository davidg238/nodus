// examples/door/queue.toit — the deferred-close queue codec. Depth-1: at most one pending
// close survives between wakes. Stored in a RAM Bucket (survives deep-sleep, not power loss —
// acceptable for a door event). A version marker distinguishes a real entry from
// uninitialised/garbage RAM (same discipline as schedule_store).

QUEUE-VERSION ::= 1

/** Encodes a pending-close $record ({state, event_ts, battery?}) to a versioned map for RAM storage. */
encode-queue record/Map -> Map:
  out := {"v": QUEUE-VERSION, "state": record["state"], "event_ts": record["event_ts"]}
  if record.contains "battery": out["battery"] = record["battery"]
  return out

/** Decodes a stored RAM value back to a pending-close record, or null if absent/garbage/wrong version. */
decode-queue stored/any -> Map?:
  if stored is not Map: return null
  m := stored as Map
  if (m.get "v") != QUEUE-VERSION: return null
  if not (m.contains "event_ts"): return null
  rec := {"state": m.get "state", "event_ts": m["event_ts"]}
  if m.contains "battery": rec["battery"] = m["battery"]
  return rec
