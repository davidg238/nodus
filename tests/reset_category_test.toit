// Copyright (c) 2026 Ekorau LLC

import expect show *
import esp32
import nodus.reset_category show reset-category reset-for-report

main:
  test-reset-category
  test-reset-for-report

test-reset-category:
  // Each esp32 RESET-* code maps onto the canonical neutral vocabulary.
  expect-equals "power-on"   (reset-category esp32.RESET-POWER-ON)
  expect-equals "deep-sleep" (reset-category esp32.RESET-DEEPSLEEP)
  expect-equals "software"   (reset-category esp32.RESET-SOFTWARE)
  expect-equals "external"   (reset-category esp32.RESET-EXTERNAL)
  expect-equals "panic"      (reset-category esp32.RESET-PANIC)
  expect-equals "brownout"   (reset-category esp32.RESET-BROWNOUT)

  // All watchdog variants — and a HW-caught CPU lockup — fold to the watchdog family,
  // so a real HW hang stays in porta's fault set and still triggers a northbound event.
  expect-equals "watchdog"   (reset-category esp32.RESET-INTERRUPT-WATCHDOG)
  expect-equals "watchdog"   (reset-category esp32.RESET-TASK-WATCHDOG)   // the HW check-4 case (code 6)
  expect-equals "watchdog"   (reset-category esp32.RESET-OTHER-WATCHDOG)
  expect-equals "watchdog"   (reset-category esp32.RESET-CPU-LOCKUP)

  // A power glitch is a supply-voltage fault — same family as brownout (kept in the fault
  // set; the precise cause is preserved in reset_code).
  expect-equals "brownout"   (reset-category esp32.RESET-POWER-GLITCH)

  // Genuinely unmapped / debug codes fall back to unknown rather than being interpreted.
  expect-equals "unknown"    (reset-category esp32.RESET-UNKNOWN)
  expect-equals "unknown"    (reset-category esp32.RESET-SDIO)
  expect-equals "unknown"    (reset-category esp32.RESET-USB)
  expect-equals "unknown"    (reset-category esp32.RESET-JTAG)
  expect-equals "unknown"    (reset-category esp32.RESET-EFUSE)
  expect-equals "unknown"    (reset-category -1)

test-reset-for-report:
  // No marker → the plain platform mapping, regardless of the code.
  expect-equals "deep-sleep" (reset-for-report esp32.RESET-DEEPSLEEP --reboot-commanded=false)
  expect-equals "power-on"   (reset-for-report esp32.RESET-POWER-ON --reboot-commanded=false)
  expect-equals "watchdog"   (reset-for-report esp32.RESET-TASK-WATCHDOG --reboot-commanded=false)

  // Marker set → "software", overriding the deep-sleep the commanded reboot actually woke
  // as. The raw reset_code (carried separately) still says deep-sleep — they disagree by
  // design (category = node attribution, code = mechanism).
  expect-equals "software"   (reset-for-report esp32.RESET-DEEPSLEEP --reboot-commanded=true)
  // The override is unconditional on the marker, never gated on the code.
  expect-equals "software"   (reset-for-report esp32.RESET-POWER-ON --reboot-commanded=true)
