# clock example — loop-forever digital clock (design)

**Date:** 2026-06-07
**Status:** approved
**Target HW:** fw_keyboard node (`fwkb`, classic ESP32, 320×240 true-color TFT).

## Goal

A minimal `nodus` example: an always-on `run-loop` payload that shows a digital clock on
the TFT — the time in a large font, updated once per minute, with the date at about half size
centered below it. Deliberately the *anti–PID-faceplate*: it must stay well inside the
no-PSRAM ESP32 memory budget where the PID faceplate OOMs.

## Layout (320×240, centered)

```
            14:30            <- time, sans_24_bold (~24 px), the largest stock bitmap font
        Sat 2026-06-07       <- date, sans_12 (half the time size), centered below
```

- Time: 24-hour `HH:MM` (no seconds).
- Date: weekday + ISO, e.g. `Sat 2026-06-07`.
- Timezone: Arizona = POSIX `MST7` (UTC−7, no DST), as an editable `TZ` constant.

## Components

- `clock_format.toit` — **pure, host-tested**: given the broken-out fields (h, m, year,
  month, day, weekday), returns the time string and the date string. No hardware, no clock.
  Also `seconds-to-next-minute s/int -> int` (pure) for the sleep cadence.
- `clock.toit` — `main`: the device shell.
  1. `set-timezone TZ`.
  2. Bring up the TFT via `fw_keyboard.Keyboard-Driver` (`fw.on`; `fw.display`).
  3. `display.max-patch-size = SMALL` — cheap insurance against canvas fragmentation
     (a once/min clock is light, but keep the habit).
  4. Create two persistent `Label`s (time `sans_24_bold`, date `sans_12`), centered via the
     font's text width; `display.add` each; `display.draw` once for the initial paint.
  5. Loop forever: read `Time.now.local`; format; **only when a string changed, mutate
     `label.text=` and `display.draw`** — pixel_display repaints just that label's dirty
     rectangle (text replaced in place; the screen is NOT rewritten). Then sleep
     `seconds-to-next-minute` so the display flips at :00.
- `tests/clock_format_test.toit` — host suite for the pure formatting + cadence.

## Why it fits where the PID faceplate didn't

Updates **once per minute**, and each redraw is a single small text bounding box, not
320-wide bars churning at 4 Hz. The malloc heap sees a couple of tiny, short-lived strip
canvases per minute → no fragmentation, no supervisor-poll OOM. In-place `Label.text=`
mutation (not a full-screen repaint) is the core of this.

## Deploy

```bash
PORTA_SERVER=http://<gw>:6970 nodus run examples/clock/clock.toit -d <node> \
    --lifecycle run-loop --trigger boot
porta device set-power-mode always-on -d <node>
```
Verify on HW: the time renders large + centered, the date below; at the next minute the time
flips with no full-screen flicker; the node stays online (no OOM) indefinitely.

## Out of scope (possible follow-ups)

- Fonts larger than 24 px (would need a custom/scaled font — stock tops out at 24).
- Seconds display, 12-hour mode, alarms, brightness, NTP done in-payload (the supervisor
  already keeps the RTC credible via `clock_sync`).
