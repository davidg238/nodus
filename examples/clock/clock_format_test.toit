// Copyright (c) 2026 Ekorau LLC

// examples/clock/clock_format_test.toit
import expect show *
import .clock_format show weekday-name format-time format-date seconds-to-next-minute

main:
  // weekday-name: ISO Monday=1 .. Sunday=7.
  expect-equals "Mon" (weekday-name 1)
  expect-equals "Sat" (weekday-name 6)
  expect-equals "Sun" (weekday-name 7)

  // format-time: zero-padded 24-hour HH:MM.
  expect-equals "14:30" (format-time 14 30)
  expect-equals "09:05" (format-time 9 5)
  expect-equals "00:00" (format-time 0 0)
  expect-equals "23:59" (format-time 23 59)

  // format-date: "<Wd> YYYY-MM-DD".
  expect-equals "Sat 2026-06-07" (format-date 6 2026 6 7)
  expect-equals "Mon 2026-01-05" (format-date 1 2026 1 5)
  expect-equals "Fri 2026-12-25" (format-date 5 2026 12 25)

  // seconds-to-next-minute: 60 - s, clamped to >= 1.
  expect-equals 60 (seconds-to-next-minute 0)
  expect-equals 30 (seconds-to-next-minute 30)
  expect-equals 1  (seconds-to-next-minute 59)
  expect-equals 1  (seconds-to-next-minute 60)   // leap second → still sleep at least 1s.

  print "clock_format OK"
