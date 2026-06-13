// Copyright (c) 2026 Ekorau LLC

// src/print_ring.toit — a bounded in-RAM ring of raw print lines for one wake
// window. Lives in the spawned hub process; drained once per wake. RAM-only.
/**
A bounded ring of print entries (each a Map with "ts" and "text" keys). At
  capacity, $add evicts the oldest entry and counts the drop; $drain returns
  every buffered entry oldest-first (after an optional dropped-count marker)
  and empties the ring.
*/
class PrintRing:
  cap_/int
  entries_/Deque := Deque
  dropped_/int := 0

  constructor --cap/int=64:
    if cap < 1: throw "INVALID_ARGUMENT"
    cap_ = cap

  /** Appends $entry; at capacity evicts the oldest entry and increments the drop count. */
  add entry/Map -> none:
    if entries_.size >= cap_:
      entries_.remove-first
      dropped_++
    entries_.add entry

  /** Number of entries currently buffered (excludes the drain marker). */
  size -> int: return entries_.size

  /**
  Returns all entries oldest-first (after an optional dropped-count marker)
    and empties the ring. The marker Map contains "ts", "text", and "dropped"
    keys when drops have occurred.
  */
  drain -> List:
    out := []
    if dropped_ > 0:
      out.add {"ts": 0, "text": "print: dropped $dropped_", "dropped": dropped_}
      dropped_ = 0
    while not entries_.is-empty: out.add entries_.remove-first
    return out
