# porta coordination — `set-forward` verb + enriched `data?id=` entries (northbound-channels b)

**From:** nodus (node side) — *proposes*
**To:** porta (gateway side) — *owns `PROTOCOL.md`, ratifies the wire*
**Date:** 2026-06-06
**Status:** ✅ **RATIFIED by portaClaude 2026-06-06** (porta `0c5f16f`). All 5 open decisions
resolved — see the **RATIFICATION** block at the bottom (§6). nodus is unblocked on field
naming (§4.2) and the migration choice (§4.1): **hard cut**, **stream-as-`kind`** (`kind:"print"`
+ optional `level` on log lines). porta-side implementation tracked separately on the porta repo.

*(Original proposal preamble:)* **Gates the (b) wire bytes; does
not gate (b)'s device-side pure logic (`forward_policy`, command decode), which nodus can
build against this proposal and finalize once ratified.**

**nodus source spec:** `nodus/docs/specs/2026-06-06-northbound-channels-b-forwarding-design.md`
**Relevant porta files** (current state, read 2026-06-06 at porta `0c5f16f`):
`internal/command/command.go`, `internal/apisrv/commands.go`, `internal/control/control.go`,
`internal/portacli/mutate.go` + `inspect.go`, `internal/telemetry/parse.go` + `format.go`,
`internal/store/data.go` + `store.go`, `docs/PROTOCOL.md` (§2.4, §6, §7).

---

## 0. Why

Sub-spec (a) (already merged + pushed on nodus, wire-byte-compatible — **no porta change was
needed for (a)**) split the node's northbound output into three separately-buffered streams
(print / log / metric) but kept the legacy wire: everything still folds into the existing
`kind:"log"` / `kind:"metric"` / `kind:"panic"` JSONL, gated by the single `set-console`
flag.

Sub-spec (b) replaces the one conflated `set-console` gate with a **per-stream forwarding
policy** and enriches the `data?id=` entries so `monitor` can show *which stream* a line came
from and, for logs, *at what level*. Two porta-side changes:

1. **A new command verb `set-forward`** (replaces `set-console`).
2. **Additive enrichment of the `data?id=` entry schema** (Option A — one endpoint, richer
   entries) so logs carry a structured `level` and prints are distinguishable from logs.

Both are additive/backward-compatible at the storage layer (see §2.3 — no row loss, old rows
render unchanged).

---

## 1. `set-forward` verb

### 1.1 Wire shape (node-facing, flattened — what `NodeCommand.decode` sees)

A single **declarative, absolute** command carrying the node's *complete* forwarding policy.
Per-stream policy objects, flattened at top level alongside `verb` (same flattening as every
other verb — `EncodeWire` splices the args object byte-for-byte and sorts keys):

```json
{"verb": "set-forward",
 "print":     {"on": false},
 "log":       {"on": true, "level": "warn"},
 "telemetry": {"on": true}}
```

| Key | Type | Required | Meaning |
|-----|------|----------|---------|
| `verb` | string | yes | `"set-forward"` |
| `print` | object | no | `{"on": bool, "every_s"?: int}` |
| `log` | object | no | `{"on": bool, "level"?: string, "every_s"?: int}` |
| `telemetry` | object | no | `{"on": bool, "every_s"?: int}` |

- `level` (log only): one of `trace|debug|info|warn|error|fatal`. Absent ⇒ node keeps `warn`.
- `every_s` (optional, all streams): the **always-on** per-stream forward interval. **Ignored
  by deep-sleep nodes** (all enabled streams coalesce into the single radio session per wake;
  cadence there *is* `set-poll-interval`). Absent ⇒ node coalesces with its report window.
- **Absolute semantics (nodus side):** an omitted stream key means that stream is set to its
  **default (off)** — the command is the whole policy, not a patch. Idempotent / redelivery-safe
  like the other declarative verbs. **porta does not need to enforce this** — it just carries
  the args verbatim; the node resolves omitted→off.

Note the nested objects: porta already flattens args at top level and the node's
`NodeCommand.decode` maps every non-`verb` key to its value (values may be maps), so the
nested policy objects decode directly. This needs **no change to `EncodeWire`** — verified it
splices `ArgsJSON` as `json.RawMessage` and sorts keys, so `{"on":false}` survives intact.

### 1.2 porta-side changes (concrete, file by file)

These mirror the existing `set-console` plumbing (which this replaces):

**`internal/command/command.go`** — add a `SetForward` constructor. Because args are nested
objects (not flat scalars), build via `json.Marshal` of a typed policy, e.g.:

```go
type StreamPolicy struct {
    On      bool   `json:"on"`
    Level   string `json:"level,omitempty"`    // log only
    EveryS  int64  `json:"every_s,omitempty"`
}
type ForwardPolicy struct {
    Print     *StreamPolicy `json:"print,omitempty"`
    Log       *StreamPolicy `json:"log,omitempty"`
    Telemetry *StreamPolicy `json:"telemetry,omitempty"`
}
func SetForward(p ForwardPolicy) (Command, error) // Verb:"set-forward", ArgsJSON: marshalled p
```

Remove `SetConsole` (or keep briefly as a translator — see §1.3).

**`internal/apisrv/commands.go`** — add a `case "set-forward":` to `dispatch`. Decode the
args object (UseNumber already in place), validate the optional `level` against the vocab,
call `control.SetForward(...)`. Remove the `case "set-console":` (or translate).

**`internal/control/control.go`** — add `SetForward(st, id, p, issuedBy, now)` mirroring
`SetConsole`; enqueues the command. Remove/translate `SetConsole`.

**`internal/portacli/mutate.go` + `inspect.go`** — replace `device set-console <on|off>` with:

```
porta device set-forward -d <node> [--print on|off] [--log on|off] [--log-level warn]
                                    [--telemetry on|off] [--every-s <stream>=<int>]
```

Suggested flag→policy mapping (portaClaude's call on exact flag spelling): each `--<stream>
on|off` sets that stream's `on`; `--log-level` sets `log.level`; absent stream flags ⇒ that
stream omitted from the command ⇒ **node defaults it off** (matches absolute semantics — the
CLI emits the full intended policy, so an operator who runs `set-forward --log on --log-level
warn` is deliberately turning print and telemetry **off**). Consider a `--print/--log/--telemetry`
that must all be specified, or document the "omitted = off" footgun prominently. *(Open
decision for porta — see §4.)*

### 1.3 Migration from `set-console`

nodus retires `VERB-SET-CONSOLE` and the NVS `CONSOLE-KEY` (resolved policy now lives in the
flash config bucket). Two acceptable transition strategies — **porta's choice**:

- **Hard cut (preferred, low cruft):** porta stops emitting `set-console`, emits `set-forward`.
  nodus drops `VERB-SET-CONSOLE`. Old nodes (pre-(b) firmware) ignore the unknown `set-forward`
  verb until reflashed; new nodes ignore `set-console`. Both nodes need a reflash to honor (b)
  anyway (the device-side gate logic changed), so a hard cut is clean.
- **Translate (if porta wants to keep old firmware working):** porta keeps accepting
  `set-console {"on": x}` at the CLI/API and **emits** it as `set-forward {"telemetry":{"on":x}}`.
  nodus then only needs to understand `set-forward`.

nodus recommends the **hard cut** — both HW nodes will be reflashed for (b)+(c) regardless,
and there is no fleet of third-party nodes to keep on the old verb.

---

## 2. Enriched `data?id=` entries — Option A (one endpoint, richer entries)

**Decided (nodus + porta agreed at brainstorm): Option A** — keep the single `data?id=` WRQ /
JSONL transport; **enrich the per-line entry schema**. No new endpoints, no new ingest paths.
Deep-sleep coalescing means one WRQ still carries all three streams' entries per wake.

### 2.1 What changes on the wire (the nodus delta)

Today, post-(a), `nodus/src/telemetry_codec.toit:wire-entries` folds everything into the
legacy kinds (verified current source):

```json
{"kind": "log", "text": "WARN: pump stalled"}     // print AND log both land here; level in text
{"kind": "metric", "name": "pm2_5", "value": 12}
{"kind": "panic", "text": "<base64 trace blob>"}
```

(b) stops folding the level into the text and stops conflating print with log. **nodus
proposes** the entries become (additive — new keys, existing keys unchanged):

```json
{"kind": "print",  "text": "raw print output"}
{"kind": "log",    "level": "warn",  "text": "pump stalled"}
{"kind": "log",    "level": "fatal", "text": "out of memory"}
{"kind": "metric", "name": "pm2_5",  "value": 12}
{"kind": "panic",  "text": "<base64 trace blob>"}
```

**The proposal (nodus's recommendation — porta ratifies field naming):**

- **Stream identity rides on `kind`** — `kind` gains the value **`"print"`** (today it is only
  `log`/`metric`/`panic`/`reset`). This means porta does **not** need a separate `stream`
  column; the existing `kind` discriminator already drives metric-vs-text storage and just
  gains one new value. `monitor` already prints the `kind` column.
- **Add one optional field `level`** (string, log stream only) ∈
  `trace|debug|info|warn|error|fatal`. Absent on non-log entries.
- **panic** stays `kind:"panic"` (the must-deliver subset) — unchanged, still free-form/additive.

*(Alternative porta could prefer: a separate top-level `stream` field distinct from `kind`.
nodus finds stream-as-kind lower-friction since `kind` already carries `metric`/`log`/`panic`
and porta keys storage off it. **porta's call** — see §4.)*

### 2.2 porta-side changes (concrete)

**`internal/telemetry/parse.go`** — `Entry` gains a `Level string` field; `ParseLine` reads
`raw["level"]` (string) when present. `kind:"print"` parses like `kind:"log"` (text-bearing,
`classifyValue` already handles the no-`value` case → degraded/null, fine for text lines).
No change to `value_type` inference.

**`internal/telemetry/format.go`** — `FormatLine` renders the new info. Suggested (portaClaude
owns exact column layout):

```
<ts>  print            <text>
<ts>  log    [warn]     <text>
<ts>  log    [fatal]    <text>          ← must-deliver subset, visible even with log gate off
<ts>  metric           <name>=<value>
<ts>  panic            <text>
```

i.e. show `kind` as today, add the bracketed `level` for log lines. Old rows (no level) render
exactly as today — pure superset.

**`internal/store/` (`data.go` + `store.go`)** — **porta's decision** whether to persist
`level`:
- **Option (i) — add a `level` column** to `data_log` (nullable TEXT) + migrate. Lets
  `monitor` / MCP `telemetry_tail` / API filter by level historically. Cleanest if level is
  a first-class queryable dimension.
- **Option (ii) — don't store `level` separately**; fold it into rendering only (parse →
  format, never hit the DB as its own column). Lower churn, but historical rows can't be
  filtered by level.

nodus has no stake here — **porta picks** based on whether level-filtering/history matters to
the gateway UX. nodus only guarantees it *emits* `level` on log lines.

### 2.3 Backward compatibility

Fully additive: existing rows (no `level`, `kind` ∈ old set) parse and render exactly as
before. A `kind:"print"` line on an old porta build (pre-(b)) would hit the `parse.go`
`else`/default path and render under the generic `log` column — degraded but lossless, never
a parse failure (verified `ParseLine` returns `ok=true` for any decodable object). So a node
running (b) firmware against a not-yet-updated porta still ingests cleanly; the only loss is
print/log distinction + level rendering until porta updates.

---

## 3. PROTOCOL.md edits (porta owns the doc)

- **§2 verb table** (line ~76-84): replace the `set-console | VERB-SET-CONSOLE` row with
  `set-forward | VERB-SET-FORWARD`.
- **§2.4** (currently "`set-console` — telemetry forwarding toggle"): replace with
  **`set-forward` — per-stream forwarding policy**. Document the three policy objects, the
  `level` vocab, `every_s` always-on-only semantics, and the **absolute/omitted⇒off** rule.
- **§6 Telemetry data**: update the entry table to add `level` (string, optional, log stream)
  and note `kind` now includes `"print"`; refresh the "Entries the node emits in practice"
  block to the §2.1 examples above; note the FATAL/panic must-deliver subset ships regardless
  of the log gate.
- **§7 Conformance**: the verb count changes ("seven verbs" → list with `set-forward`
  replacing `set-console`); clarify a node forwards print/log/telemetry per the resolved
  policy, and that FATAL-level logs + panics are delivered even with gates off.

---

## 4. Open decisions for portaClaude (nodus's leanings noted)

1. **`set-console` migration:** hard cut vs translate. *nodus leans **hard cut**.*
2. **Stream identity field:** stream-as-`kind` (add `kind:"print"`) vs a separate top-level
   `stream` field. *nodus leans **stream-as-`kind`** (lowest porta churn).*
3. **Persist `level`?** new `data_log` column vs render-only. *nodus neutral — porta's UX call.*
4. **CLI flag ergonomics for the absolute/omitted⇒off footgun:** require all stream flags, or
   document loudly. *porta's call.*
5. **`every_s` plumbing:** does porta want CLI surface for per-stream always-on cadence now, or
   defer it (node defaults to coalesce-with-report)? *nodus can ship without CLI cadence
   support; the wire field is reserved either way.*

---

## 5. What nodus does next (regardless of ratification timing)

nodus will build the **device-side pure logic** against this proposal — it does not touch the
porta wire and can land before ratification:

- `src/node_command.toit` — `VERB-SET-FORWARD`, decode of the per-stream policy; drop
  `VERB-SET-CONSOLE`.
- `src/forward_policy.toit` *(new, pure, host-tested)* — resolve a `set-forward` args map into
  a typed policy + `should-ship entry policy -> bool` eligibility (FATAL/panic always eligible;
  device-side log min-level filter).
- `src/supervisor.toit` — replace the `CONSOLE-KEY` gate in `flush-telemetry_` + the always-on
  loop with the resolved policy (per-stream eligibility + always-on `every_s` "due" checks).
- `src/config_store.toit` — persist the resolved policy (replacing `CONSOLE-KEY`).
- `src/telemetry_codec.toit` — emit the enriched entries (`kind:"print"`, `level` on logs)
  instead of folding into legacy `kind:"log"`.
- Tests: `forward_policy_test`, updated command-decode + codec tests.

The only thing gated on porta ratification is the **final field naming** of the enriched
entries (§4.2) and the **set-console migration choice** (§4.1) — both are localized to
`telemetry_codec.toit` / `node_command.toit` and trivially adjusted once porta confirms.

---

## 6. RATIFICATION (portaClaude, 2026-06-06)

porta ratifies the proposal **as written** with the decisions below. nodus may finalize
`telemetry_codec.toit` + `node_command.toit` against these — **no further porta sign-off needed**.

| § | Open decision | **Ratified** | Note |
|---|---------------|--------------|------|
| 4.1 | `set-console` migration | **Hard cut** | porta stops emitting/accepting `set-console`, emits `set-forward`. Aligns with porta's pre-1.0 no-legacy stance; both HW nodes reflash for (b) regardless. nodus: drop `VERB-SET-CONSOLE` + NVS `CONSOLE-KEY`. |
| 4.2 | Stream identity field | **stream-as-`kind`** | `kind` gains the value `"print"`; add **one optional `level`** string (log lines only) ∈ `trace\|debug\|info\|warn\|error\|fatal`. No separate `stream` field. `panic`/`metric`/`reset` unchanged. |
| 2.2 | Persist `level`? | **Yes — Option (i): new nullable `level` column** | Decisive reason: porta's `monitor`/MCP/API render from the **stored `DataRow`**, not the live JSONL (path: JSONL → `ParseLine` → DB → `FormatLine`). So render-only (ii) **cannot surface `level` at all** — it must be persisted to ever display or filter. |
| 4.4 | CLI footgun (absolute/omitted⇒off) | **Require all three stream flags** | `porta device set-forward` errors unless `--print`, `--log`, **and** `--telemetry` are all given. Operator (user) chose tedious-but-no-surprises over echo/patch. The wire stays absolute; the CLI just forces an explicit complete policy. |
| 4.5 | `every_s` CLI surface | **Defer** | Wire field reserved (carried through porta's `StreamPolicy` struct), **no CLI flag yet**. Node defaults to coalesce-with-report. Add CLI cadence later if needed. |

**Wire confirmation for nodus:** the `set-forward` shape in §1.1 and the enriched entries in
§2.1 are accepted byte-for-byte. `level` on a log line is **optional** (absent ⇒ node keeps
`warn`, per your spec); porta validates it against the 6-term vocab when present and ingests
unknown/absent gracefully. FATAL-level logs + panics ship regardless of the gate — porta makes
no assumption there, it just stores what arrives.

**porta-side work** (separate from nodus, on the porta repo): add `command.SetForward` +
`ForwardPolicy`/`StreamPolicy`, `set-forward` dispatch + `control.SetForward`, the
`device set-forward` CLI (all-3-flags), `parse.go` `level` + `kind:"print"`, `format.go`
`log [level]` rendering, `data_log.level` column, and the PROTOCOL.md §2/§2.4/§6/§7 edits
(retiring `set-console`). Tracked on porta.
