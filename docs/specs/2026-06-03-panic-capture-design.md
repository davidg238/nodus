# nodus — panic capture & forward (design)

Date: 2026-06-03
Status: approved
Repo: nodus (node side). Consumes the porta-owned contract.

## 1. Goal

When a Toit payload on this node throws an **uncaught exception** ("panic"), the
system emits an encoded trace that today is printed to **serial only** and never
crosses the network. This work makes the node *forward* that trace to the gateway
as a dedicated telemetry entry, so a porta operator can read a symbolicated stack
trace remotely (`porta monitor` / `porta panic show`, built separately).

This is the **nodus capture** half of porta's S6 "client-side panic decode" effort.
porta owns the contract and the gateway/CLI side; nodus conforms to the contract.

**Canonical contract (porta, normative):**
- `~/workspaceToit/porta/docs/PANIC-REPORTING.md` — the panic-report wire contract
  (§1 normative wire shape; §3 recommended Toit implementation).
- `~/workspaceToit/porta/docs/PROTOCOL.md` §6 — the `kind:"panic"` telemetry row.

The porta retain/decode/CLI side is a separate sub-project, verified against
synthetic `kind:"panic"` rows; it does **not** depend on this landing. This piece
is what makes the live hardware end-to-end real.

## 2. Wire shape (from the contract — do not re-litigate)

One telemetry entry on the existing `data?id=<mac>` JSONL path:

```json
{"kind": "panic", "text": "<base64 of the raw trace bytes>"}
```

- `text` is `base64.encode` (RFC 4648 standard alphabet) of the **raw trace
  bytes byte-for-byte** — no wrapping, prefix, or mutation. The embedded program
  UUID is what selects the snapshot on decode, so any mutation breaks decoding.
- Gated by the same `set-console` telemetry-forwarding toggle as all telemetry.
- Best-effort, subject to the buffer bound; MUST NOT block/destabilize the node;
  MUST NOT replace existing serial-trace behavior.
- `kind` is free-form at the gateway (stored verbatim) — additive, no gateway
  schema/ingest change.

## 3. SDK mechanism (verified against the pinned SDK)

`system.api.trace` (`lib/system/api/trace.toit`) defines `TraceService`:
- selector uuid `41c6019e-ca48-4847-9673-0869355da76a`, **major 0 / minor 2**;
- `handle-trace message/ByteArray -> ByteArray?`, `HANDLE-TRACE-INDEX 0`.

`lib/system/trace.toit:send-trace-message` (called by every process on an uncaught
exception) routes the trace to a registered `TraceService` provider:
- return **`null`** ⇒ "handled, system does nothing";
- return **the message** ⇒ system's built-in handler still runs (prints to serial).

It wraps the provider call in `try/finally`: if `handle-trace` *throws*, the system
still forwards the original bytes to serial and resets its cached client. So a
forwarding bug can never lose the serial trace — we still wrap defensively.

The system routes **every** process's trace to the one registered provider, so
payload panics in other processes are captured. A panic in the forwarding process
itself (or before registration) falls back to serial only — acceptable.

## 4. Components

### 4.1 `src/trace_service.toit` (new)

`TraceServiceProvider extends services.ServiceProvider implements services.ServiceHandler`:

```toit
class TraceServiceProvider extends services.ServiceProvider
    implements services.ServiceHandler:
  buffer_/TelemetryBuffer
  constructor .buffer_:
    super "porta/trace" --major=0 --minor=2
    provides TraceService.SELECTOR --handler=this
  handle index/int arguments/any --gid/int --client/int -> any:
    if index == TraceService.HANDLE-TRACE-INDEX: return handle-trace arguments
    unreachable
  handle-trace message/ByteArray -> ByteArray?:
    catch --trace:                                   // never swallow a trace
      buffer_.add {"kind": "panic", "text": base64.encode message}
    return message                                   // serial behavior unchanged
```

Imports: `system.services`, `system.api.trace show TraceService`,
`encoding.base64`, `.telemetry_buffer show TelemetryBuffer`.

The provider holds an injected `TelemetryBuffer` (same instance the telemetry
provider buffers into), so `handle-trace` appends directly — no cross-process RPC.

### 4.2 Wire-up in `supervisor.toit:spawn-remoting_`

Today the buffer is constructed inline inside `TelemetryServiceProvider`. Hoist it
to a shared local and install both providers in the same (already-early) remoting
process, before any payload runs:

```toit
buffer := TelemetryBuffer --cap=128
(TelemetryServiceProvider buffer).install
(TraceServiceProvider buffer).install
```

Both `handle-trace` (panic) and `log`/`report` (routine) append to the one buffer
that `flush-telemetry_` drains and ships once per wake (deep-sleep) or per window
(always-on). Latency is unchanged: in deep-sleep, `flush-telemetry_` runs after
payloads finish and before sleep, so a payload panic ships the **same wake**.

### 4.3 Drop-resistant `TelemetryBuffer.add` (telemetry_buffer.toit)

Today `add` drops the blind oldest at capacity, which can evict a **root-cause
panic at the front** when a later log flood fills the buffer. Make panics
drop-resistant: at capacity, evict the oldest **non-`panic`** entry instead.

```toit
add entry/Map -> none:
  if entries_.size >= cap_:
    victim := -1
    for i := 0; i < entries_.size; i++:
      if (entries_[i].get "kind") != "panic": victim = i; break
    if victim >= 0:
      entries_.remove --at=victim
      dropped_++
    else:                       // buffer is all panics: keep the oldest
      dropped_++                //   (root-cause) panics, drop the incoming entry
      return
  entries_.add entry
```

`Deque` (the backing) supports `operator []` and `remove --at` (verified). The
eviction scan runs only at capacity; `cap_=128` makes it negligible. The existing
`dropped_` counter and the drain-time "dropped N entries" marker are unchanged —
the marker stays a generic `log` line. This protects the panic across the case
plain FIFO loses (early panic + later log flood) and, in an all-panic flood,
retains the earliest (root-cause) panics.

This is a nodus-local enhancement beyond the best-effort contract minimum; it does
not change the wire shape or add immediacy.

## 5. Data flow

```
payload (any process) throws uncaught
  → system send-trace-message → TraceServiceProvider.handle-trace  [remoting process]
  → buffer.add {kind:"panic", text:b64};  return message  (serial still prints)
  → flush-telemetry_ drains buffer → data?id=<mac> JSONL WRQ  (when set-console on)
  → gateway ingest: data_log row kind="panic"  (porta, separate)
  → porta monitor / panic show: jag decode <text>  (porta, separate)
```

`build-data-body` (telemetry_codec.toit) JSON-encodes each entry map as-is, so a
panic entry ships as a JSONL line with **no codec change**.

## 6. Testing (host, TDD)

`tests/trace_service_test.toit` (new):
- `handle-trace bytes` appends exactly one `{"kind":"panic","text":base64(bytes)}`
  to an injected buffer **and** returns the identical `bytes`.
- Forwarding-failure path: a `TelemetryBuffer` subclass whose `add` throws →
  `handle-trace` still returns `bytes` (no silent swallow; serial preserved).

`tests/telemetry_buffer_test.toit` (extend):
- At capacity, a `panic` at the front survives a flood of `log` adds (an oldest
  `log` is evicted; `dropped_` increments; the panic is still drained).
- Mixed buffer: oldest non-`panic` is the victim even when a panic precedes it.
- All-`panic` at capacity: the incoming entry is dropped; the oldest panics remain.
- Non-panic eviction still increments the dropped count / emits the drain marker.

Run: `toit tests/trace_service_test.toit`, `toit tests/telemetry_buffer_test.toit`.

## 7. Hardware e2e (later, needs the porta side too)

Deploy a payload that throws via `porta run`, enable `set-console on`, induce the
panic, and confirm the decoded stack trace appears in `porta monitor -d <node>
--follow` / `porta panic show`. A throwaway "panic-on-purpose" example payload is
deferred to that session, not built here.

## 8. Out of scope

- The porta Go side (snapshot retention, monitor auto-decode, `panic list/show`) —
  separate repo/branch/plan.
- Immediate flush-on-panic (rejected: would require the remoting process to signal
  the supervisor process to flush; risks the contract's "MUST NOT destabilize").
- Decoding system/firmware-level panics needing the envelope (`jag decode
  --envelope`); this targets payload exceptions whose program snapshot suffices.
- Any change to the wire shape, telemetry_codec, the telemetry service API, or the
  gateway.
