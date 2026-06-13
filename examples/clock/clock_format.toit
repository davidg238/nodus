// Copyright (c) 2026 Ekorau LLC

// examples/clock/clock_format.toit — pure formatting + cadence for the digital clock.
// No hardware and no clock reads here, so it is host-testable: clock.toit injects the
// broken-out Time.now.local fields and the current second.

WEEKDAYS_ ::= ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

/** The 3-letter name for an ISO $weekday (Monday=1 .. Sunday=7). */
weekday-name weekday/int -> string:
  return WEEKDAYS_[weekday - 1]

/** Formats the 24-hour time as zero-padded "HH:MM" from $h (0-23) and $m (0-59). */
format-time h/int m/int -> string:
  return "$(%02d h):$(%02d m)"

/** Formats the date as "<Wd> YYYY-MM-DD", e.g. "Sat 2026-06-07". */
format-date weekday/int year/int month/int day/int -> string:
  return "$(weekday-name weekday) $(%04d year)-$(%02d month)-$(%02d day)"

/**
Seconds to sleep until the next minute boundary, given the current second $s (0-59, or 60 on
  a leap second). At s=0 that is a full minute (60); never returns less than 1.
*/
seconds-to-next-minute s/int -> int:
  return max 1 (60 - s)
