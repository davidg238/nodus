// Copyright (c) 2026 Ekorau LLC

import expect show *
import nodus.clock_sync show needs-sync CREDIBLE-MIN-S RESYNC-AFTER-S

main:
  test-not-credible
  test-credible-and-fresh
  test-credible-but-stale

test-not-credible:
  // A cold-boot clock reads the 1970 epoch (well below the credibility floor): always sync,
  // regardless of any stored last-sync value (which is meaningless after a power loss).
  expect (needs-sync 0 null)
  expect (needs-sync 135 null)                       // ~the observed cold-boot door reading.
  expect (needs-sync (CREDIBLE-MIN-S - 1) null)
  expect (needs-sync (CREDIBLE-MIN-S - 1) 1)         // stale value ignored; clock not credible.

test-credible-and-fresh:
  now := CREDIBLE-MIN-S + 10 * RESYNC-AFTER-S      // a plausible deployment time.
  // Credible and synced within the window → no sync needed (free on most wakes).
  expect-not (needs-sync now now)
  expect-not (needs-sync now (now - 1))
  expect-not (needs-sync now (now - (RESYNC-AFTER-S - 1)))

test-credible-but-stale:
  now := CREDIBLE-MIN-S + 10 * RESYNC-AFTER-S
  // Credible but never recorded, or older than the resync window → drift-correct.
  expect (needs-sync now null)
  expect (needs-sync now (now - RESYNC-AFTER-S))
  expect (needs-sync now (now - 2 * RESYNC-AFTER-S))
