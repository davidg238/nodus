# Northbound channels (c) — the door example (deep-sleep sensor)

**Status:** approved design (brainstorm), ready for implementation plan
**Date:** 2026-06-06
**Part of:** the *node northbound-channel* redesign (sub-specs **a → b → c**)
**Depends on:** (a) the Print/Log/Telemetry hub + per-stream rings; (b) the `set-forward`
forwarding policy. Door diagnostics use the standard `log` package (a); door data uses the
porta `TelemetryService` (a), forwarded per the `telemetry` gate (b).
**Prior art:** `~/workspaceToit/door_switch` (battery door switch: captive portal, wake on
door activation, MQTT-SN transmit; includes a DigiKey "Implementing Hardware Switch Debounce"
note) and `~/workspaceToit/tsk_pwr_sw/switch.toit` (the edge→delay→resample debounce pattern).

---

## 1. Context

nodus has **no deep-sleep duty-cycle example** — every shipped node (`vin`) is always-on.
The **door** is the first: a battery-powered reed-switch door sensor that sleeps, wakes on a
door edge (or a long keep-alive timer), reports, and sleeps again. It is also the **first
consumer that proves the clean channels** — leveled `log` diagnostics + pure-metric telemetry
on the porta sink, forwarded under `set-forward`.

The design is power-driven: the Wi-Fi radio bring-up is a **~400 mA spike** vs **~40 mA**
running, so the goal is to **pay the radio spike only on door OPENs** (the actionable, often
security-relevant event) and **batch closes for free**.

---

## 2. Scope & non-goals

**In scope:**
1. The **`door` example** sub-package (`examples/door/`) — a deep-sleep, run-once payload
   implementing the power state machine.
2. A **supervisor wake-arming change**: implement the parsed-but-dead `gpio-low` (ext1
   `ALL_LOW`) and, when a pin is declared with **both** `gpio-high` and `gpio-low`, arm the
   **opposite** of the pin's current level (= "wake on change", in Artemis vocabulary). The
   door is its first consumer; the change is generic.
3. **Debounce** as host-tested pure logic.
4. A small **timestamped telemetry** affordance so a *deferred* close carries its true event
   time (§7).

**Out of scope (sibling examples / later):** `tphv` (BME280 + battery, deep-sleep interval,
**`MqttSnService`** sink — the non-porta telemetry demonstrator) and `motion`
(wake→observe→sleep, needs an imperative wake service). Reed-switch hardware wiring. The
captive-portal provisioning from the old `door_switch` (nodus uses flash-time provisioning).

---

## 3. Behaviour — the power state machine

Door state ↔ pin level via a configured mapping (reed NO/NC); below, "open"/"closed" are the
debounced logical states.

1. **OPEN wake** → bring the radio up, **report the open immediately**, then **stay awake
   ≤ 5 s** watching the pin (reuses the supervisor's existing `OBSERVE` window).
   - **Close within 5 s** → report it too (radio already up — nearly free) → sleep.
   - **No close in 5 s** → sleep, **armed for CLOSE**.
2. **CLOSE wake (standalone)** → **do not bring the radio up**. **Queue** the close
   transition (+ its event timestamp, + optional battery) to RTC, then sleep, **armed for
   OPEN**.
3. **Next OPEN wake** → report the **queued close first** (with its real earlier timestamp),
   **then** the open → back to step 1.
4. **Keep-alive timer wake** (long poll interval) → the radio comes up for the poll anyway,
   so it reports current state and **flushes any queued close** — bounding how stale a
   buffered close can get.

**How "no radio on close" falls out of (a)+(b)** — no new mechanism:
- The poll is already gated by `poll-due` (timer); a close wake *within* the interval skips
  the gateway poll.
- Telemetry flush already early-returns on an empty ring before opening Wi-Fi. On a close
  wake the payload **pushes nothing** (it only writes RTC) → metric ring empty → no flush →
  no radio. On an open wake it **pushes rows** → ring non-empty → flush (if the `telemetry`
  gate is on) → radio. The door's power policy is therefore *entirely payload-side*; the
  supervisor stays generic.

---

## 4. Wake mechanism

- The payload declares triggers **`gpio-high` + `gpio-low` on the same reed pin** — both are
  real Artemis triggers, so we stay within the Artemis vocabulary (no `gpio-change`
  extension).
- Per sleep the supervisor reads the pin's current level and **arms the opposite edge**
  (currently-low → ext1 `ANY_HIGH`; currently-high → ext1 `ALL_LOW`). The level→arm-mode
  choice is a **pure function**, host-tested; the `esp32.enable-external-wakeup` call stays
  on device. This makes both step-1→2 ("armed for close") and step-2→3 ("armed for open")
  fall out of one generic rule.
- **ext1 single-mode limitation is moot:** because exactly one edge is armed per sleep, the
  classic-ESP32 "one global ext1 mode (ANY_HIGH *or* ALL_LOW) per sleep" constraint never
  bites. ext1 requires RTC-capable GPIOs.
- **GPIO choice:** the reed pin is a configured RTC-capable GPIO. **For fast HW testing on
  fwkb, use the onboard select/BOOT button (GPIO0** — RTC-capable, active-low via pull-up):
  pressing/releasing the button stands in for door close/open, no reed wiring needed.

---

## 5. Debounce

Mechanical switches (and reed contacts) bounce. The pure logic mirrors
`tsk_pwr_sw/switch.toit` and the DigiKey note: **on detecting an edge, wait the bounce
window first, then resample; accept the transition only if the new level is stable.**

- Modelled as a pure function over (sample reads, elapsed time, bounce-window) → debounced
  level / accepted-transition — host-tested with synthetic bounce sequences. The actual
  `Pin.get` / `sleep` are injected so the decision logic has no hardware dependency.
- **Deep-sleep adaptation:** a GPIO wake can fire mid-bounce, so the very first thing the
  payload does after waking is **wait the bounce window, then read** the stable level before
  deciding open/closed. The same debounce guards the in-window close detection (step 1).
- Bounce window is a small constant (≈ 50 ms, per the prior art); configurable.

---

## 6. Persistence — the deferred-close queue

- Stored in **`Bucket --ram`** (survives deep sleep, not power loss — acceptable for a door
  event), following the same pattern as (a)'s `schedule_store` migration. **Not** raw
  `rtc-user-bytes`, **not** flash (no wear, near-zero cost).
- **Queue depth is 1:** there is only ever one pending close before the next open or
  keep-alive flushes it. The record holds `{state: closed, event_ts, battery?}`.
- A validity marker / versioned key distinguishes a real queued entry from
  uninitialised/garbage RAM (same discipline as `schedule_store`).

---

## 7. Telemetry & logging (consuming a + b)

**Telemetry (data plane, porta sink):**
- Door transitions are **metric rows** via `TelemetryServiceClient.report` — `door` = `1`
  (open) / `0` (closed). Optional `battery` metric from an ADC read (host-simulatable).
- **Deferred-close timestamp:** a close queued on a prior wake must report its *true* event
  time, not the replay time. The current `report name value` carries no caller timestamp, so
  the door needs a **timestamped variant** — a small additive extension,
  `report name value --timestamp=event-ts` (default: now). This is the one telemetry-service
  touch (a)'s pure-metric path needs for (c); flagged as a dependency.
- Forwarding is governed by the **`telemetry` gate** (b). On a deep-sleep node everything
  coalesces into the wake's single radio session.

**Diagnostics (control plane, leveled log):**
- The payload uses the standard `log` package — e.g. `log.info "armed for close"`,
  `log.info "queued close @ <ts>"`, `log.warn` on a GPIO/debounce anomaly. Captured by the
  supervisor's `LogService` (a), forwarded per the `log` gate + min-level (b); `FATAL`/panic
  always delivered.

---

## 8. Pure vs device split

**Host-tested pure logic (the bulk of the correctness):**
- Debounce decision (§5).
- Level → open/closed mapping (reed NO/NC).
- Arm-opposite-of-current-level decision (§4) — lives supervisor-side but is a pure fn.
- "What to push" given (debounced state, RTC queue): emit `[queued-close?, open]` vs queue
  close vs nothing (§3).
- Queue record encode/decode + validity (§6).

**Device-only:** `gpio.Pin` reads, ADC battery read, `Bucket --ram` I/O,
`esp32.enable-external-wakeup` arming, deep-sleep.

---

## 9. Testing

**Host suites:** debounce, level mapping, arm-opposite, the push-decision state machine,
queue encode/decode — each a focused `*_test.toit`.

**fwkb HW test (fast path):** flash the door payload, **use the onboard select/BOOT button
(GPIO0)** as the door contact. Observe over serial: press (close) within 5 s of a release
(open) → one radio session reporting both; a standalone press → no radio, `queued close` log
line; next release → reports the deferred close (earlier ts) then the open. Confirm the
keep-alive flush. Confirm zero radio bring-up on a standalone close (the power claim).

---

## 10. Deliverables

- `examples/door/` — sub-package (`package.yaml` with a `path: ../..` dep on `nodus`),
  `door.toit` entrypoint (run-once, deep-sleep), README, `door.pod.yaml` (lifecycle
  `run-once`, triggers `gpio-high`+`gpio-low` on the pin + a long keep-alive `interval`).
- Pure modules + tests: `debounce`, door state machine, queue codec (host-tested).
- `src/supervisor.toit` / `src/triggers.toit` — implement `gpio-low` arming + arm-opposite
  for both-edge pins; pure decision fn + test.
- `src/telemetry_service.toit` — additive `report … --timestamp` variant (§7).
- Sibling examples (`tphv` with `MqttSnService`, `motion`) are separate follow-on specs.
