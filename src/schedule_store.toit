// Copyright (c) 2026 Ekorau LLC

// device/schedule_store.toit
import system.storage

/**
Wall-clock microseconds that advance across deep-sleep. Time.monotonic-us
  (default --since-wakeup=false) already accumulates time spent in deep sleep,
  so it is a monotonic clock across sleep cycles without any additional offset.
*/
clock-us -> int:
  return Time.monotonic-us

/**
Scheduler state backed by a RAM $storage.Bucket. RAM buckets survive deep-sleep
  but NOT a cold power-cycle, so an empty bucket (no $LAST-POLL-KEY) is a cold
  boot: last-poll reads 0, forcing the first wake to poll. $wakes is incremented
  on each construction. Replaces the deprecated esp32.rtc-user-bytes backing.
*/
class ScheduleStore:
  static LAST-POLL-KEY ::= "last-poll-us"
  static WAKES-KEY ::= "wakes"
  bucket_/storage.Bucket

  constructor .bucket_:
    next-wakes := (bucket_.get WAKES-KEY --if-absent=: 0) + 1
    bucket_[WAKES-KEY] = next-wakes

  last-poll-us -> int:
    return bucket_.get LAST-POLL-KEY --if-absent=: 0

  last-poll-us= value/int -> none:
    bucket_[LAST-POLL-KEY] = value

  /** Returns the cumulative wake count since the last cold boot (including this wake). */
  wakes -> int:
    return bucket_.get WAKES-KEY --if-absent=: 0
