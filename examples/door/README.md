# door — deep-sleep battery reed door sensor (northbound-channels c)

nodus's first **deep-sleep duty-cycle** example. A battery reed-switch door sensor that
sleeps, wakes on a door edge (or the keep-alive timer), reports, and sleeps again. It is also
the first consumer to prove the clean northbound channels: pure-metric telemetry on the porta
sink (a), forwarded under the `telemetry` gate (b), with leveled `log` diagnostics.

## Power story

The Wi-Fi radio bring-up is a ~400 mA spike vs ~40 mA running, so the goal is to **pay the
radio spike only on door OPENs** (the actionable, often security-relevant event) and **batch
closes for free**:

1. **OPEN wake** → report the open, stay awake ≤5 s watching for a quick close (reported too,
   radio already up), then sleep armed for CLOSE.
2. **Standalone CLOSE wake** → **no radio**: queue the close (+ its true timestamp) to RAM,
   sleep armed for OPEN.
3. **Next OPEN wake** → report the queued close first (its real earlier time), then the open.
4. **Keep-alive timer wake** → the radio is up for the poll anyway, so it flushes any queued
   close — bounding how stale a buffered close can get.

"No radio on a standalone close" needs no new supervisor mechanism: the payload pushes
nothing on a close → the metric ring stays empty → `flush-telemetry_` early-returns before
Wi-Fi. The radio comes up only when there is something eligible to ship.

## Required forwarding policy

For the power story to hold, **print and log forwarding must be off** so the supervisor's
own serial chatter never brings the radio up on a close wake:

```
porta device set-forward -d <node> --print off --log off --telemetry on
```

FATAL-level logs and panics always ship regardless of the gates.

## fwkb HW test (no reed wiring)

The reed pin defaults to **GPIO0 — the onboard SELECT/BOOT button** (RTC-capable, active-low
via pull-up). Press = closed, release = open.

1. Flash a door node (`nodus flash …`), provision the gateway, set the forwarding policy above.
2. Deploy: `porta container install door <door.bin> -d <node> --lifecycle run-once` (or
   `nodus run examples/door/door.toit -d <node> --lifecycle run-once`).
3. Observe over serial / `nodus monitor`:
   - Release (open) then press (close) within 5 s → one radio session reporting both.
   - A standalone press (close) → no radio, a `queued close` log line.
   - Next release (open) → reports the deferred close (earlier ts) then the open.
   - Confirm the keep-alive flush and **zero radio bring-up on a standalone close**.

## Pure vs device

Host-tested pure logic carries the correctness: `debounce.toit`, `door_logic.toit` (reed
level→state + the wake push-decision), `queue.toit` (the deferred-close codec), and the
supervisor's `wake_arm.toit` (arm the opposite edge). `door.toit` is the thin device shell:
`gpio.Pin` reads, the RAM `Bucket`, the telemetry RPC, deep-sleep.
