# Northbound channels (b) — forwarding flags, cadences & porta wire

**Status:** approved design (brainstorm), ready for implementation plan
**Date:** 2026-06-06
**Part of:** the *node northbound-channel* redesign (sub-specs **a → b → c**)
**Depends on:** sub-spec (a) (`2026-06-06-northbound-channels-a-service-hub-design.md`) — the device-side Print/Log/Telemetry hub + per-stream rings
**Relates to:** porta `docs/PROTOCOL.md` (§2 command vocab, §1 `data?id=` ingest); `src/node_command.toit`; `src/supervisor.toit` (`flush-telemetry_`, the `console_forward` gate)

---

## 1. Context

Sub-spec (a) gives the device three clean, separately-buffered streams (print, log,
metric) but **changes no wire behavior** — the legacy `console_forward` flag still gates a
single combined flush. Sub-spec (b) replaces that one conflated gate with a proper,
per-stream forwarding policy and the porta wire to carry it.

**Locked from the (b) framing brainstorm:**

- **Control plane is porta-only, non-pluggable** (a key porta↔nodus property): `print`,
  `log`, and the health `report` always go to porta. Only the **data plane (telemetry)** is
  pluggable, and pluggability is *pure service composition* — an app targets a **specific**
  telemetry service (`"porta/telemetry"`, a future `MqttSnService`, …), with **no
  least-common-denominator interface and no fallback**. That composition lives in the app +
  its deployed sink pod and **bypasses the porta data path entirely**, so it is **out of
  scope here**. (b) governs only the **porta-bound** streams.
- **Cadence collapses in deep-sleep.** On a deep-sleeping node every enabled stream ships in
  the single radio session per wake (coalesced); the cadence *is* `set-poll-interval`.
  **Per-stream cadence only bites on always-on nodes.**
- **`set-console` is conflated** — porta PROTOCOL §2.4 itself defines it as the
  "telemetry forwarding toggle." It is retired here.

---

## 2. Scope & non-goals

**In scope:**
1. The **`set-forward`** command verb (the per-stream forwarding policy) — §4.
2. **Forwarding semantics** — gates, log min-level, the FATAL/panic must-deliver subset,
   conservative defaults — §3.
3. **Cadence** — deep-sleep coalescing vs always-on per-stream intervals — §6.
4. The **porta-side contract to negotiate** (verb + ingest + `monitor`) — §4, §5, §7.

**Out of scope:** the device-side hub/rings (sub-spec a); the door consumer (sub-spec c);
pluggable non-porta sinks / `MqttSnService` (app composition, demonstrated by the `tphv`
example, not a wire concern here); flash-durable buffering.

---

## 3. The forwarding model

Three independent **porta-bound** gates, replacing the single `console_forward`:

| Stream | Gate | Extra | Default |
|--------|------|-------|---------|
| print | on/off | — | **off** |
| log | on/off | **device-side min-level** (INFO/WARN/ERROR/…) | **off** (level WARN when enabled) |
| telemetry | on/off | — (porta `"porta/telemetry"` sink only) | **off** |

- **FATAL / panic is a must-deliver subset:** log entries at `FATAL` (and the existing
  `panic` capture) ship **regardless of the log gate** — generalizing today's "panic
  survives buffer eviction." The log gate + min-level govern only INFO/WARN/ERROR.
- **Conservative defaults:** every gate defaults **off** — a node ships nothing northbound
  beyond the mandatory health `report` and the FATAL/panic must-deliver subset until an
  operator opts in. (Preserves today's "ships nothing unless `console_forward` on"
  behavior; avoids surprise radio cost on battery nodes.)
- **Device-side min-level filtering:** the `LogRing` drops below-threshold entries at the
  source, so sub-threshold logs cost neither RAM nor radio.

---

## 4. The `set-forward` verb

A single **declarative, absolute** verb carrying the node's *complete* forwarding policy —
the most redelivery-safe shape (one command = full desired state) and a minimal protocol
addition. Replaces `set-console`.

### Wire shape

```json
{"verb": "set-forward",
 "print":     {"on": false},
 "log":       {"on": true, "level": "warn"},
 "telemetry": {"on": true}}
```

Args are per-stream **policy objects**. porta flattens the args map at the top level and
`NodeCommand.decode` maps every non-`verb` key to its value; values may be maps, so the
nested objects decode directly.

| Key | Type | Required | Meaning |
|-----|------|----------|---------|
| `verb` | string | yes | `"set-forward"` |
| `print` | object | no | `{"on": bool, "every_s"?: int}` — omitted = unchanged? **No** (see absolute semantics below) |
| `log` | object | no | `{"on": bool, "level"?: string, "every_s"?: int}` |
| `telemetry` | object | no | `{"on": bool, "every_s"?: int}` |

- **`level`** (log only): min-level name; one of `trace|debug|info|warn|error|fatal`. Absent
  ⇒ keep `warn`.
- **`every_s`** (optional, all streams): the **always-on** forward interval for that stream.
  **Ignored in deep-sleep** (coalesced at the poll-interval). Absent ⇒ a sensible default
  (e.g. coalesce with the report window).

### Semantics

- **Declarative & absolute:** a `set-forward` command specifies the desired forwarding
  state. To keep redelivery and "later wins" trivially safe, an **omitted stream key means
  that stream is set to its default (off)** — the command is the whole policy, not a patch.
  (If partial updates prove desirable, that is a deliberate later change, not the v1
  contract.)
- **Idempotent:** re-applying the same command is a no-op; redelivery-safe like every other
  declarative verb.
- **Persistence:** the resolved policy is stored in the flash config bucket (replacing the
  single `CONSOLE-KEY`), read each wake.

### Migration from `set-console`

`set-console` is removed from the vocabulary. During transition porta MAY translate a legacy
`set-console {"on": x}` into `set-forward {"telemetry": {"on": x}}`; nodus need not retain
`VERB-SET-CONSOLE` once porta stops emitting it. The NVS `CONSOLE-KEY` is migrated/retired.

---

## 5. Data `?id=` ingest shape — DECIDED: Option A (one typed `data?id=` endpoint)

Today the device ships one `data?id=` WRQ carrying `kind`-tagged JSONL; (a) preserves that
shape. (b) **keeps the single `data?id=` endpoint and enriches the entry schema**: each JSONL
line is tagged by stream (`print` / `log` / `metric`) and, for logs, carries a structured
`level`. `monitor` renders per-stream + level from the tag.

Rationale: lowest porta-side friction — porta already ingests `kind`-tagged JSONL, so this
extends the entry schema rather than adding transport surface (no new WRQ handlers / ingest
paths for streams that all land on the same node row). Device-side coalescing means a
deep-sleep wake still ships all three streams' entries in a single WRQ.

The exact entry schema (tag/level field names) is the porta-coordinated detail — see §7;
porta owns the wire and ratifies it.

*(Rejected: split `print?id=` / `log?id=` / `data?id=` endpoints — cleaner transport
separation but three handlers + three ingest/store paths for no rendering benefit.)*

---

## 6. Cadence

- **Deep-sleep:** no per-stream cadence. All enabled streams drain into the one radio
  session per wake; the rhythm is `set-poll-interval`. `every_s` is ignored.
- **Always-on:** each enabled stream may forward on its own `every_s` interval; absent ⇒
  coalesce with the existing report window (`REPORT-INTERVAL`). The supervisor's always-on
  loop gains per-stream "due" checks alongside the existing report/poll cadence.

---

## 7. porta coordination (cross-repo)

porta owns the command vocabulary, report schema, and TFTP surface; nodus **proposes**,
portaClaude **ratifies**. Items to land on the porta side:

- **Verb:** add `set-forward` (encode in `gateway/command.toit`); retire/translate
  `set-console`; expose via the CLI (e.g. `porta device set-forward -d <node> --log warn
  --telemetry on --print off`).
- **Ingest:** the §5 decision (Option A enriched entries vs B split endpoints).
- **`monitor`:** render per-stream + log level; ensure the FATAL/panic must-deliver subset
  is visible even with gates off.
- **PROTOCOL.md:** document `set-forward` (new §2.x), update §2.4 (`set-console` removed),
  and the `data?id=` entry schema.

---

## 8. Testing

**Host-testable (pure logic):**
- `set-forward` decode → resolved policy (absolute semantics: omitted key ⇒ off; level
  parse; bad level rejected).
- Gate application: which ring entries are eligible to ship for a given policy; FATAL/panic
  always eligible regardless of the log gate; device-side min-level filtering.
- Always-on per-stream `every_s` "due" logic.

**Host envelope / integration:**
- A policy round-trip: apply `set-forward`, emit entries across streams/levels, assert only
  eligible entries reach the (stubbed) sink, FATAL always does.

**Device (optional):** confirm coalesced single-WRQ shipping on a deep-sleep wake.

---

## 9. Deliverables

- `src/node_command.toit` — `VERB-SET-FORWARD`, decode of the per-stream policy; remove
  `VERB-SET-CONSOLE` (or translate).
- `src/forward_policy.toit` *(new, pure)* — resolve a `set-forward` args map into a typed
  policy; eligibility decision (`should-ship entry policy -> bool`, FATAL-always); host-tested.
- `src/supervisor.toit` — replace the `CONSOLE-KEY` gate in `flush-telemetry_` and the
  always-on loop with the resolved policy; per-stream eligibility + always-on `every_s`.
- `src/config_store.toit` — persist the forwarding policy (replacing `CONSOLE-KEY`).
- Tests: `forward_policy_test`, updated command-decode tests.
- **porta-side** (separate, coordinated): `set-forward` verb + CLI, ingest schema, `monitor`
  rendering, PROTOCOL.md.
