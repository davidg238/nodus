// Copyright (c) 2026 Ekorau LLC

// tests/schedule_store_test.toit
import expect show *
import system.storage
import nodus.schedule_store show ScheduleStore

main:
  // Fresh (cold-boot equivalent): empty bucket → last-poll 0, wakes counts this construction.
  bucket := storage.Bucket.open --ram "porta/schedule-test"
  bucket.remove "last-poll-us"   // ensure a clean slate for a repeatable run
  bucket.remove "wakes"

  s1 := ScheduleStore bucket
  expect-equals 0 s1.last-poll-us
  expect-equals 1 s1.wakes

  // Round-trip last-poll-us.
  s1.last-poll-us = 123_456
  expect-equals 123_456 s1.last-poll-us

  // A new construction over the SAME (surviving) bucket counts another wake and
  // reads back the persisted last-poll-us (the deep-sleep-survives semantics).
  s2 := ScheduleStore bucket
  expect-equals 2 s2.wakes
  expect-equals 123_456 s2.last-poll-us

  bucket.remove "last-poll-us"
  bucket.remove "wakes"
  print "schedule store OK"
