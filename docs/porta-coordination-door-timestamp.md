# porta coordination — metric `ts` on `data?id=` entries (northbound-channels c)

**From:** nodus (node side) — *proposes*
**To:** porta (gateway side) — *owns `PROTOCOL.md`, ratifies the wire*
**Date:** 2026-06-06
**Status:** proposed — porta side built in parallel by claudePorta
**nodus source spec:** `nodus/docs/specs/2026-06-06-northbound-channels-c-door-example-design.md` §7

## Why

The (c) door example defers a standalone CLOSE to RAM and replays it on the next OPEN /
keep-alive wake. A deferred close must report its **true earlier event time**, not the
replay time. Today every `data?id=` entry is ingest-stamped by porta; per-entry `ts` from
the ring is dropped at `wire-entries`. (c) needs the metric's event `ts` to survive to porta.

## The wire delta (additive)

`nodus/src/telemetry_codec.toit:wire-entries` now emits `ts` (int, ns since epoch) on every
metric entry:

```json
{"kind": "metric", "name": "door", "value": 0, "ts": 1717689600000000000}
```

- `ts` is the event time captured at `TelemetryServiceClient.report … --timestamp`. For
  live (non-deferred) metrics it is the report instant; for a replayed deferred close it is
  the **original close instant**.
- Fully additive: `print` / `log` / `panic` / `reset` entries are unchanged. An un-updated
  porta ignores the extra key and ingest-stamps as before (lossless degradation).

## porta-side work (separate, on the porta repo)

- `internal/telemetry/parse.go` — read `raw["ts"]` (int, ns) on metric entries when present;
  fall back to ingest time when absent.
- Persist/render the metric event time from `ts` so the deferred close shows its real time.
- PROTOCOL.md §6 — note metric entries may carry an optional `ts` (ns since epoch, event time).
