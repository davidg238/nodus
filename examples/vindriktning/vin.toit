// Copyright (c) 2026 Ekorau LLC

// examples/vindriktning/vin.toit — VINDRIKTNING (PM1006) air-quality payload, run-loop.
// A reader task fills a bounded window from the (bursty) PM1006; a report task every
// REPORT-INTERVAL ships the olympic (trimmed) mean and checks in to the supervisor's
// WatchdogService — but only when a frame has arrived since the last checkin, so the
// heartbeat reflects real sensor liveness and cannot lie. Telemetry forwarding must be
// on (`porta device set-forward --print off --log off --telemetry on`) for values to ship.
//
// Always-on payload: never returns. Install with --lifecycle=run-loop on an always-on
// node. LED (active-low, LED-PIN): idle off, 40ms ON pulse as each frame arrives.
import gpio
import .vindriktning show Vindriktning
import .olympic show olympic-mean
import .window show Window
import log
import nodus.telemetry_service show TelemetryServiceClient
import nodus.watchdog_service show WatchdogServiceClient

RX-PIN ::= 21
LED-PIN ::= 13
WINDOW-CAP ::= 16              // ~3-4x expected frames per interval (bursty/sparse).
REPORT-INTERVAL ::= Duration --s=60
CHECKIN-DEADLINE-MS ::= 200_000

main:
  led := gpio.Pin LED-PIN --output
  led.set 1                   // active-low: OFF — idle
  sensor := Vindriktning RX-PIN
  window := Window WINDOW-CAP
  frame-since-checkin := false

  task::                      // reader: fill the window, flag liveness
    while true:
      sensor.next
      window.add sensor.air-quality
      frame-since-checkin = true
      led.set 0; sleep --ms=40; led.set 1

  tel := TelemetryServiceClient
  tel.open
  wd := WatchdogServiceClient
  wd.open
  // register returns false until the supervisor has tracked this container (startup/
  // restart race) — retry until it sticks, then check in periodically.
  while not (wd.register CHECKIN-DEADLINE-MS): sleep --ms=100

  while true:                 // report task
    sleep REPORT-INTERVAL
    seen := frame-since-checkin
    frame-since-checkin = false
    if seen: wd.checkin       // gated: only ping when the sensor is actually producing
    snapshot := window.values
    if snapshot.size >= 3:    // olympic-mean requires >= 3 samples
      pm25 := olympic-mean snapshot
      log.info "vin: pm25=$pm25 (olympic of $(snapshot.size))"
      tel.report "pm25" pm25
