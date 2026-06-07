// examples/door/door.toit — battery reed door sensor, deep-sleep run-once. Wakes on a door
// edge (ext1, armed opposite by the supervisor) or the keep-alive timer, reports the
// transition as porta telemetry (door=1 open / 0 closed), and on a standalone CLOSE queues it
// to RAM WITHOUT bringing the radio up: it pushes nothing -> the metric ring stays empty ->
// the supervisor's flush never opens Wi-Fi. The next OPEN / keep-alive replays the deferred
// close with its true earlier timestamp. Diagnostics go through `log`; for the power story the
// node's forwarding policy must be `--print off --log off --telemetry on` (FATAL/panic still
// always ship). Install with --lifecycle=run-once on a deep-sleep node.
import esp32
import gpio
import log
import system.storage
import nodus.telemetry_service show TelemetryServiceClient
import .debounce show debounced-level
import .door_logic show STATE-OPEN STATE-CLOSED level-to-state decide-push PushDecision
import .queue show encode-queue decode-queue

REED-PIN ::= 0             // GPIO0 = onboard SELECT/BOOT button on fwkb (RTC-capable, active-low).
REED-NO ::= true           // normally-open reed (and the active-low button): level 0 = closed.
BOUNCE-MS ::= 50           // resample window per the prior art.
SAMPLES ::= 5              // reads taken across the bounce window.
OBSERVE-CLOSE-MS ::= 5000  // after an OPEN, stay awake this long watching for a quick close.
QUEUE-KEY ::= "pending-close"

main:
  ram := storage.Bucket.open --ram "door"
  pin := gpio.Pin REED-PIN --input --pull-up
  state := read-state pin
  pending := decode-queue (ram.get QUEUE-KEY --if-absent=: null)
  // A door-edge-only wake (ext1) is the only case where the radio is NOT already coming up.
  edge-wake := esp32.wakeup-cause == esp32.WAKEUP-EXT1

  decision := decide-push --state=state --pending=pending --keep-alive=(not edge-wake) --now=Time.now.s-since-epoch --battery=read-battery
  apply-decision decision ram

  // Spec §3 step 1: on an OPEN, stay awake briefly watching for a quick close (radio is/will
  // be up, so a close within the window is nearly free).
  if state == STATE-OPEN: watch-for-close pin ram

  pin.close
  // The supervisor waits for this run-once payload, flushes the metric ring (radio up iff
  // non-empty), arms the next ext1 wake from the settled level, and deep-sleeps.

/** Reads the debounced logical door state: sample across the bounce window, settle, map. */
read-state pin/gpio.Pin -> string:
  samples := []
  SAMPLES.repeat:
    samples.add pin.get
    sleep --ms=(BOUNCE-MS / SAMPLES)
  level := debounced-level samples
  if level == null:
    log.warn "door: level never settled, using last sample"
    level = samples.last
  return level-to-state level --reed-no=REED-NO

/** Persists the queue, then pushes the decision's metric rows (radio bring-up is the supervisor's). */
apply-decision decision/PushDecision ram/storage.Bucket -> none:
  if decision.queue != null:
    ram[QUEUE-KEY] = encode-queue decision.queue
    log.info "door: queued close @ $(decision.queue["event_ts"]) (no radio)"
  else:
    ram.remove QUEUE-KEY
  if decision.rows.is-empty: return
  tel := TelemetryServiceClient
  tel.open
  try:
    decision.rows.do: | r/Map | tel.report r["name"] r["value"] --timestamp=(r.get "ts")
    log.info "door: reported $(decision.rows.size) row(s)"
  finally:
    tel.close

/** After an OPEN, watch up to OBSERVE-CLOSE-MS; report a debounced close if it happens, then return. */
watch-for-close pin/gpio.Pin ram/storage.Bucket -> none:
  deadline := Time.monotonic-us + OBSERVE-CLOSE-MS * 1000
  while Time.monotonic-us < deadline:
    sleep --ms=BOUNCE-MS
    if (read-state pin) == STATE-CLOSED:
      log.info "door: close within observe window"
      // pending was already flushed + cleared by the OPEN apply-decision above, so it is null here.
      d := decide-push --state=STATE-CLOSED --pending=null --keep-alive=true --now=Time.now.s-since-epoch --battery=read-battery
      apply-decision d ram
      return

/** Battery voltage via ADC, or null when the board carries no divider. Device-only stub for now. */
read-battery -> float?:
  return null   // Wire an adc.Adc read on the battery-divider pin when the HW has one (optional, spec §7).
