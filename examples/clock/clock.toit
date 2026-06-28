// Copyright (c) 2026 Ekorau LLC

// examples/clock/clock.toit — loop-forever digital clock on the fw_keyboard TFT.
// The time shows in a large monospace font with the date at half size centered below it,
// updated once a minute by REPLACING the Label text in place: only the changed text's dirty
// rectangle is repainted, the screen is never rewritten. That keeps the per-update canvas
// tiny, so it stays well inside the no-PSRAM ESP32 memory budget (unlike the PID faceplate).
// Install as an always-on run-loop payload. The device real-time clock is kept credible by
// the supervisor's NTP sync (src/clock_sync.toit), so this just reads Time.now.
import font show Font
import font_x11_adobe.typewriter_24_bold as time-glyphs
import font_x11_adobe.typewriter_12 as date-glyphs
import fw_keyboard show Keyboard-Driver
import nodus.profiling show profilable
import pixel-display show *
import pixel-display.true-color show WHITE
import .clock_format show format-time format-date seconds-to-next-minute

TZ ::= "MST7"        // Arizona (UTC-7, no DST). Edit for your timezone (POSIX TZ string).
MAX-PATCH-SIZE ::= 600  // Small per-draw strip canvases — cheap fragmentation insurance.
CENTER-X ::= 160     // Horizontal center (display is 320 wide in landscape).
TIME-Y   ::= 110     // Baseline y of the large time line (tune on HW).
DATE-Y   ::= 150     // Baseline y of the half-size date line.

main:
  set-timezone TZ

  fw := Keyboard-Driver
  fw.on
  display := fw.display
  display.max-patch-size = MAX-PATCH-SIZE
  display.background = 0x000000
  display.remove-all

  time-font := Font [time-glyphs.ASCII]
  date-font := Font [date-glyphs.ASCII]

  now := Time.now.local
  time-str := format-time now.h now.m
  date-str := format-date now.weekday now.year now.month now.day
  time-label := Label --x=CENTER-X --y=TIME-Y --alignment=ALIGN-CENTER --color=WHITE --font=time-font --text=time-str
  date-label := Label --x=CENTER-X --y=DATE-Y --alignment=ALIGN-CENTER --color=WHITE --font=date-font --text=date-str
  display.add time-label
  display.add date-label
  display.draw

  profilable "clock"  // opt-in to porta's profile verb; spawns a background watcher task.

  last-time := time-str
  last-date := date-str
  while true:
    // Sleep to the next minute boundary so the display flips at :00.
    sleep --ms=((seconds-to-next-minute Time.now.local.s) * 1000)
    t := Time.now.local
    dirty := false
    ts := format-time t.h t.m
    if ts != last-time:
      time-label.text = ts        // Replace the text in place; only its dirty rect repaints.
      last-time = ts
      dirty = true
    ds := format-date t.weekday t.year t.month t.day
    if ds != last-date:
      date-label.text = ds
      last-date = ds
      dirty = true
    if dirty: display.draw
