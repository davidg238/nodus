# Northbound channels (a) — supervisor service hub + buffers

**Status:** approved design (brainstorm), ready for implementation plan
**Date:** 2026-06-06
**Part of:** the *node northbound-channel* redesign (sub-specs **a → b → c**)
**Relates to:** `src/supervisor.toit` (`spawn-remoting_`, deep-sleep loop), `src/telemetry_service.toit`, `src/telemetry_buffer.toit`, `src/schedule_store.toit`; SDK `system.api.print` / `system.api.log`; the `door` example (the eventual consumer, sub-spec c)

---

## 1. Context & the conflation being fixed

Today the supervisor conflates several distinct northbound streams onto **one mixed buffer
and one mis-named flag**:

- `telemetry_buffer` holds heterogeneous entries keyed by `kind` (`log` / `metric` /
  `panic` / `reset`) — diagnostics and application data share one ring.
- The `console_forward` flag (NVS `CONSOLE-KEY`, wire verb `set-console`) **does not forward
  the serial console** — it is simply the on/off gate for shipping that mixed buffer to porta
  (`supervisor.toit:149`, `:339`). Raw `print` output never leaves the device.

The redesign separates the streams into a clean model (the full model is the parent project;
this sub-spec builds only the **device-side hub + buffers**, no forwarding policy yet):

| # | Stream | Mechanism | Plane |
|---|--------|-----------|-------|
| 1 | health / report | poll PUT *(exists, unchanged here)* | control |
| 2 | **log** | `LogService` (supervisor-provided) | control |
| 3 | **console** | `PrintService` (supervisor-provided) | control |
| 4 | **telemetry** | `TelemetryService` `metric` rows *(exists, narrowed to pure metrics)* | data |
| – | local UART | fallback when a provider is absent | local |

### Locked decisions (settled in the framing brainstorm — not re-litigated here)

- **The supervisor is the hub.** It *provides* `PrintService` and `LogService` so every
  container's `print` / `log.*` funnels to it — no payload code change. (Confirmed by the
  framework: `system.api.print`, `system.api.log` are `system.services` services any
  container can provide.)
- **Provider precedence is solved by priority.** Register at
  `ServiceProvider.PRIORITY-PREFERRED-STRONGLY` (0xf0) to supersede the system default
  (`PRIORITY-NORMAL`, 0x80). **Verified on a host two-container spike (2026-06-06):** an
  emitter container's `print` and `log.warn` were captured by a separate captor's providers,
  beating the host firmware's own default `PrintService`; `log.warn` arrived **structured**
  at `level=3`, and a `print_` line correctly bypassed capture.
- **Capture impl uses `print_`.** The low-level `print_` (→ `write-on-stdout_`) is *not*
  routed through `PrintService`, so it is simultaneously the **write-through tee to UART**
  (local serial debug is never lost) and the **recursion break**.
- **Provide BOTH Print and Log.** If only Print is provided, log records degrade through
  `StandardLogService_ → print` into the raw-print stream, losing levels/structure.
- **Persistence uses one SDK abstraction: `storage.Bucket`**, with lifetime as the scheme
  knob — `--ram` (survives deep sleep, not power loss) vs `--flash` (survives power loss).
  `rtc-user-bytes` is **deprecated**; new cross-sleep state uses `Bucket --ram`.
- **Tier-1 (transient) only.** In-wake buffers are in-RAM rings, drained before sleep. No
  flash-durable queues (Artemis `FlashLog` / `storage.Region`) in this redesign — deferred
  as a separate decision.

---

## 2. Scope & non-goals

**In scope (sub-spec a):**

1. Supervisor provides `PrintService` and `LogService` providers, installed in
   `spawn-remoting_` before the existing 200 ms registration gate, at
   `PRIORITY-PREFERRED-STRONGLY`.
2. **Three separate in-RAM ring buffers** — print, log, metric — each with its own
   bounded capacity and eviction policy (chosen: *separate ring per stream*).
3. `TelemetryService` narrowed to **pure metrics** (the `report` path); its `log` method and
   the bespoke `kind:` tagging move out (see §4).
4. Bespoke diagnostics (watchdog lifecycle, panic, reset) become **`LogService` records at
   levels** (panic → `FATAL`).
5. Migrate `schedule_store` off deprecated `rtc-user-bytes` → `Bucket --ram` (sets the
   pattern the door's queue reuses).

**Out of scope (later sub-specs / deferred):**

- Forwarding policy — per-stream flags, cadences, min-level forwarding, deep-sleep
  coalescing, and the porta wire shape (the single declarative **`set-forward`** verb
  replacing `set-console`; the `data?id=` ingest shape; `monitor` rendering). → **sub-spec (b)**.
- The `door` example consuming these channels. → **sub-spec (c)**.
- Flash-durable buffering (tier 3). Pluggable telemetry sink (MQTT / MQTT-SN). → deferred.

This sub-spec deliberately **changes no wire behavior**: until (b) lands, the existing
`console_forward`-gated `flush-telemetry_` keeps shipping. (a) re-plumbs the device-side
producers/buffers behind that gate; the on-the-wire payload is held compatible.

---

## 3. Architecture

### 3.1 The hub

`spawn-remoting_` already spawns a long-lived process that installs the Telemetry, Control,
and Trace providers, then sleeps to outlive the wake window. This sub-spec adds two providers
to that same process:

- `PrintCaptureProvider` — provides `PrintService.SELECTOR` (one `ServiceHandler`).
- `LogCaptureProvider` — provides `LogService.SELECTOR` (a **separate** `ServiceHandler`).

> **Why separate handlers:** `PrintService.PRINT-INDEX` and `LogService.LOG-INDEX` are both
> `0`. A single handler serving both selectors could not disambiguate calls by index. The
> framework guidance and the spike both require one handler object per service.

Both register at `PRIORITY-PREFERRED-STRONGLY`. The existing `sleep --ms=200` after
`spawn-remoting_` continues to guarantee providers register before any payload container
first resolves its lazy `print`/`log` client.

### 3.2 The buffers

Three independent bounded rings, each a small focused unit (mirrors the existing
`TelemetryBuffer` shape):

| Ring | Holds | Capacity intent | Eviction when full |
|------|-------|-----------------|--------------------|
| `PrintRing` | `{ts, text}` | smallest | evict oldest freely (high-volume, low-value) |
| `LogRing` | `{ts, level, message, tags}` | medium | evict oldest **non-FATAL**; keep ERROR/FATAL; drop incoming if all-FATAL (count drops) |
| `MetricRing` | `{ts, name, value}` | medium | evict oldest |

`ts` is captured at enqueue time (`Time.now.ns-since-epoch`), per the log-me-tender pattern,
so deferred delivery (sub-spec c's door) carries true event time.

The current `TelemetryBuffer`'s "protect `panic`, prepend dropped-count marker on drain"
behavior maps onto `LogRing` (panic = `FATAL`; the dropped-count becomes a synthesized
`WARN` log entry on drain).

### 3.3 Lifetime / persistence

One abstraction, lifetime as a knob:

- **In-wake working buffers** (the three rings above): process RAM, wiped each wake. No
  storage API — just `Deque`-backed rings in the hub process.
- **Tiny cross-sleep state** (`schedule_store`; later the door queue): `Bucket --ram`
  (survives deep sleep, not power loss). Replaces deprecated `rtc-user-bytes`.
- **Power-loss-durable state** (NVS inventory, config, flags): `Bucket --flash` *(unchanged)*.

---

## 4. Data flow & component changes

### 4.1 Producers (payloads + supervisor)

- A payload that calls vanilla `print` → routed to `PrintCaptureProvider` → `print_` (UART
  tee) + `PrintRing.add`.
- A payload that calls `log.info/warn/...` → routed to `LogCaptureProvider` → `print_`
  (formatted UART tee) + `LogRing.add` (preserving `level` + tags).
- A payload that wants a **metric** calls `TelemetryServiceClient.report name value` →
  `MetricRing.add`. (The `TelemetryService.log` method is **removed**; diagnostics now go via
  the standard `log` package, which the hub captures.)
- **Supervisor-originated diagnostics** (`log-watchdog-event_`, panic/reset reporting) switch
  from `TelemetryServiceClient.log` / `kind:` entries to the standard `log` package at the
  right level (watchdog restart → `WARN`, abandoned → `ERROR`, panic → `FATAL`). The
  supervisor's own log calls resolve to the hub like any other container's.

### 4.2 Consumer (the supervisor flush, unchanged contract this sub-spec)

`flush-telemetry_` currently drains one buffer and ships `data?id=`. In (a) it drains **all
three rings** and ships them, preserving the **current wire payload** so porta needs no change
yet: re-emit print + log entries as the same `kind:"log"` JSONL shape porta already ingests
(log level folded into the text for now), and metrics as today's `kind:"metric"`. The clean
per-stream wire shape + endpoints are sub-spec (b), coordinated with porta.

> This keeps (a) a pure device-side refactor: same bytes on the wire, cleaner producers and
> buffers behind the existing `console_forward` gate.

### 4.3 Recursion / self-print safety

- Provider `print` / `log` impls call **only** `print_` for their UART tee — never `print`
  or `log` (which would re-enter the provider). Enforced by code review + a host test that
  asserts a provider-emitted line is not re-captured (the spike already demonstrates this).

---

## 5. Error handling

- **Buffer pressure:** bounded rings never grow unbounded; eviction policies in §3.2; drops
  are counted and surfaced as a synthesized `WARN` on drain (existing behavior, generalized).
- **Provider RPC failure** (a producer call throws): best-effort, swallowed by the producer
  path as today (`log-watchdog-event_` already wraps in `catch --trace`). A lost diagnostic
  line must never break payload or supervisor logic.
- **Provider not yet registered** (payload prints during the 200 ms window): the lazy client
  resolves to the system default (UART only) — line is visible locally, just not captured.
  Acceptable; matches today's ordering guarantees.
- **`Bucket --ram` read of garbage/empty** (`schedule_store` migration): same
  validity-check discipline as today's magic-number check, now expressed as a versioned key
  in the bucket (absent/garbage → fresh defaults).

---

## 6. Testing strategy

**Host-testable (pure logic, no device):**

- Each ring's eviction policy and drain ordering (`PrintRing`, `LogRing`, `MetricRing`) —
  direct unit tests, as `telemetry_buffer_test` does today.
- `LogRing` level-aware eviction (keep ERROR/FATAL; all-FATAL drop-incoming; dropped-count
  marker).
- `schedule_store` over `Bucket --ram` (host bucket) — round-trip + garbage/empty handling.

**Host envelope (multi-container, no hardware):**

- The spike, promoted to a checked-in integration test: a captor container (the real
  providers) + an emitter container, asserting cross-container capture, priority precedence,
  structured-log level preservation, and `print_` bypass.

**Device (fwkb, only if a parity check is wanted):**

- Confirm precedence over the ESP32 system default. Considered low-risk (SDK-level
  resolution identical to host); optional.

---

## 7. Risks & mitigations

- **R1 — capturing *all* prints may flood the print ring** (chatty payloads). Mitigated by
  small `PrintRing` capacity + evict-oldest; the forwarding gate (sub-spec b) decides whether
  prints leave the device at all. No durability promise for prints.
- **R2 — moving supervisor diagnostics to `log` changes their serial appearance** (now
  level-prefixed). Acceptable / arguably better; note in the change so HW serial captures
  (`serial_reset_cap.py`) expectations update.
- **R3 — `TelemetryService.log` removal** could break a current caller. Audit: only the
  supervisor's `log-watchdog-event_` and any examples use it; migrate them in the same change.
- **R4 — wire compatibility** during (a): mitigated by §4.2 (re-emit existing kinds; no porta
  change until b).

---

## 8. Deliverables

- `src/print_service.toit` — `PrintService` interface re-export client + `PrintCaptureProvider`.
- `src/log_service.toit` — `LogService` client + `LogCaptureProvider`.
- `src/print_ring.toit`, `src/log_ring.toit` — new rings (metric ring = today's
  `telemetry_buffer`, narrowed).
- `src/telemetry_service.toit` — drop `log`/`LOG-INDEX`; keep `report`/`drain`.
- `src/schedule_store.toit` — migrate to `Bucket --ram`.
- `src/supervisor.toit` — install the two providers in `spawn-remoting_`; route
  supervisor diagnostics through `log`; drain three rings in `flush-telemetry_`.
- Tests: `print_ring_test`, `log_ring_test`, updated `telemetry_buffer_test`,
  `schedule_store_test`; a host-envelope capture integration test.
