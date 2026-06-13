// Copyright (c) 2026 Ekorau LLC

// src/clock_sync.toit — keeps the device real-time clock credible so absolute event
// timestamps (e.g. a deferred door close replayed on the next wake) mean something. On a
// cold boot the ESP32 RTC starts at the 1970 epoch and then free-runs across deep-sleep
// (the RTC clock domain stays powered) but drifts — tens of seconds a day on the internal
// RC oscillator a classic DevKit uses. So Time.now is meaningless until synced once, after
// which it persists. The supervisor calls the sync from its poll path (network up) BEFORE
// it starts the run-once payloads, so even the first wake's payload reads a credible clock.
//
// This module holds only the PURE policy ($needs-sync). The NTP round-trip and
// esp32.adjust-real-time-clock live in the supervisor (device I/O, like reset_category /
// wake_arm keep their pure decisions here and the esp32 reads in the supervisor).

/**
Epoch second below which the clock is not credible — clearly before any deployment, so a
  reading under it must be the 1970 cold-boot value. 2022-01-01T00:00:00Z (matches the
  pkg-ntp settime example's credibility check).
*/
CREDIBLE-MIN-S ::= 1_640_995_200

/** Re-sync at most once a day even when the clock is already credible, to bound drift. */
RESYNC-AFTER-S ::= 86_400

/**
Returns whether the real-time clock needs an NTP sync, given the current epoch $now-s and
  the $last-sync-s of the previous successful sync (null when none is recorded).

Syncs when the clock is not yet credible (a cold-boot 1970 reading, below $CREDIBLE-MIN-S)
  or when the last successful sync is at least $RESYNC-AFTER-S old (drift correction). A
  credible clock synced within the window needs nothing, so most deep-sleep wakes pay no
  radio cost.
*/
needs-sync now-s/int last-sync-s/int? -> bool:
  if now-s < CREDIBLE-MIN-S: return true
  if last-sync-s == null: return true
  return (now-s - last-sync-s) >= RESYNC-AFTER-S
