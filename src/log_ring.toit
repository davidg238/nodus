// Copyright (c) 2026 Ekorau LLC

// src/log_ring.toit — a bounded in-RAM ring of leveled log records (and panics)
// for one wake window. Lives in the spawned hub process; drained once per wake.
import log.level show WARN-LEVEL ERROR-LEVEL

/**
A bounded ring of log entries (each a Map). At capacity, $add evicts the oldest
  entry whose level is below $ERROR-LEVEL so errors/fatals/panics survive buffer
  pressure; if every buffered entry is protected, the incoming entry is dropped.
  Drops are counted and surfaced as a leading WARN marker on $drain.
*/
class LogRing:
  cap_/int
  entries_/Deque := Deque
  dropped_/int := 0

  constructor --cap/int=64:
    if cap < 1: throw "INVALID_ARGUMENT"
    cap_ = cap

  /**
  Appends a log entry (a Map with at least a 'level' key; normal entries also
    carry 'ts', 'message', 'tags'; panic entries carry 'ts', 'message', 'panic').
    At capacity, evicts the oldest entry with level below $ERROR-LEVEL; if no
    such entry exists, drops the incoming entry instead.
  */
  add entry/Map -> none:
    if entries_.size >= cap_:
      victim := -1
      for i := 0; i < entries_.size; i++:
        if entries_[i]["level"] < ERROR-LEVEL:
          victim = i
          break
      if victim >= 0:
        entries_.remove --at=victim
        dropped_++
      else:
        // Buffer is all protected entries: keep them, drop the incoming entry.
        dropped_++
        return
    entries_.add entry

  /** Number of entries currently buffered (excludes the drain marker). */
  size -> int: return entries_.size

  /**
  Returns all entries oldest-first (after an optional WARN dropped marker) and
    empties the ring. The marker Map contains 'ts', 'level', 'message', and
    'dropped' keys when drops have occurred.
  */
  drain -> List:
    out := []
    if dropped_ > 0:
      out.add {"ts": 0, "level": WARN-LEVEL, "message": "log: dropped $dropped_", "dropped": dropped_}
      dropped_ = 0
    while not entries_.is-empty: out.add entries_.remove-first
    return out
