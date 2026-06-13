// Copyright (c) 2026 Ekorau LLC

// device/telemetry_buffer.toit — the metric ring: a bounded in-RAM ring of
// {name,value,ts?} metric entries for one wake window. Lives in the spawned hub
// process; drained once per wake before deep-sleep. RAM-only by design.
/**
A bounded ring of metric entries (each a Map with 'name' and 'value', plus an optional
  absolute-seconds 'ts' for event-timed metrics — live metrics omit it).
  At capacity, $add evicts the oldest entry and counts the drop; $drain returns
  every buffered entry oldest-first (after an optional dropped-count marker) and
  empties the ring.
*/
class TelemetryBuffer:
  cap_/int
  entries_/Deque := Deque
  dropped_/int := 0

  constructor --cap/int=128:
    if cap < 1: throw "INVALID_ARGUMENT"
    cap_ = cap

  /** Appends metric $entry (a Map with 'name','value' and an optional 'ts'); at capacity evicts the oldest entry. */
  add entry/Map -> none:
    if entries_.size >= cap_:
      entries_.remove-first
      dropped_++
    entries_.add entry

  /** Number of entries currently buffered (excludes the drain marker). */
  size -> int: return entries_.size

  /** Returns all entries oldest-first (after an optional dropped marker) and empties the ring. */
  drain -> List:
    out := []
    if dropped_ > 0:
      out.add {"dropped": dropped_}
      dropped_ = 0
    while not entries_.is-empty: out.add entries_.remove-first
    return out
