# clock

A minimal `nodus` example: an always-on `run-loop` digital clock on the fw_keyboard
320×240 TFT. The time shows in a large monospace font with the date at half size centered
below it, updated **once a minute**.

```
            14:30
        Sat 2026-06-07
```

## Design

- `clock_format.toit` — pure, host-tested formatting (`format-time`, `format-date`,
  `weekday-name`) + the `seconds-to-next-minute` sleep cadence.
- `clock.toit` — `main`: set the timezone, bring up the TFT, create two centered `Label`s
  (time `typewriter_24_bold`, date `typewriter_12`), draw once, then loop forever sleeping to
  each minute boundary and **replacing the label text in place** when it changes.

Each minute it mutates `label.text=` and calls `display.draw`, which repaints only that
label's dirty rectangle — the screen is never rewritten. Combined with the once-a-minute
cadence and the small `max-patch-size`, the per-update canvas stays tiny, so this runs
comfortably on a classic no-PSRAM ESP32 (where a fast full-screen GUI would fragment the
heap to OOM). The supervisor's NTP `clock_sync` keeps the device clock credible, so the
payload just reads `Time.now`.

## Configure

- `TZ` (in `clock.toit`) — POSIX timezone string. Default `MST7` (Arizona, UTC−7, no DST);
  e.g. `PST8PDT,M3.2.0,M11.1.0` for US Pacific.
- `TIME-Y` / `DATE-Y` — baseline positions; tune to taste on the device.

## Build & install

```bash
PORTA_SERVER=http://<gw>:6970 nodus run examples/clock/clock.toit -d <node> \
    --lifecycle run-loop --trigger boot
porta device set-power-mode always-on -d <node>
```

The largest stock bitmap font is 24 px (`font_x11_adobe`); a bigger clock face would need a
custom/scaled font.
