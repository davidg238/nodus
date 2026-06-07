# porta coordination — metric `ts` on `data?id=` entries (northbound-channels c)

**From:** nodus (node side) — *proposes*
**To:** porta (gateway side) — *owns `PROTOCOL.md`, ratifies the wire*
**Date:** 2026-06-06 (revised 2026-06-07 after HW testing — see "Revision" below)
**Status:** revised — **no porta logic change required** (the existing ingest already does the right thing)
**nodus source spec:** `nodus/docs/specs/2026-06-06-northbound-channels-c-door-example-design.md` §7

## Why

The (c) door example defers a standalone CLOSE to RAM and replays it on the next OPEN /
keep-alive wake. A deferred close must report its **true earlier event time**, not the
replay time. Historically every `data?id=` entry is ingest-stamped by porta. (c) needs a
replayed deferred close to carry its own event time so it lands at the right instant.

## Revision (2026-06-07) — seconds & absolute, not nanoseconds

The original draft (below the line) proposed `ts` in **nanoseconds**. HW testing on fwkb
exposed two problems with that:

1. **Unit mismatch.** porta stores `raw["ts"]` *verbatim* into the `ts` column, which is
   epoch **seconds** everywhere else (porta ingest-stamps tsless rows with `time.Now().Unix()`).
   A nanosecond value lands as a year-6000+ timestamp.
2. **No real clock on the device.** The ESP32 RTC starts at the 1970 epoch on a cold boot and
   the supervisor never synced it, so `Time.now` was ~seconds-since-boot, not a real date.

Both are fixed **on the nodus side**, leaving the porta wire trivial:

- The supervisor now keeps the RTC credible via **NTP** (`src/clock_sync.toit` + a sync in the
  poll path, before payloads start), so `Time.now` is real epoch and persists across deep-sleep.
- `wire-entries` emits `ts` as **absolute seconds since epoch**, and **only on event-timed
  metrics** (a replayed deferred close). **Live metrics omit `ts`** so porta ingest-stamps them
  exactly as today.

## The wire (additive, seconds)

```json
{"kind": "metric", "name": "door", "value": 0, "ts": 1717689600}   // deferred close: true event time (s)
{"kind": "metric", "name": "door", "value": 1}                      // live: no ts → porta ingest-stamps
```

- `ts`, when present, is **epoch seconds** (the original close instant for a deferred close).
- Fully additive and **backward/forward compatible**: porta already (a) ingest-stamps entries
  with no `ts`, and (b) stores a present `ts` verbatim. Feeding it seconds is correct with
  **no parse/store/handler change**.

## porta-side work

- **None required for correctness.** The existing `internal/handler/handler.go` (`!e.HasTS →
  ts = now`) + `internal/telemetry/parse.go` (`e.TS = raw["ts"]` verbatim) already do the
  right thing once the device sends seconds.
- **Optional:** PROTOCOL.md §6 — note that metric entries may carry an optional `ts` (epoch
  **seconds**, event time); live metrics omit it.

---

## (Superseded original draft — nanoseconds)

> `nodus/src/telemetry_codec.toit:wire-entries` emits `ts` (int, ns since epoch) on every
> metric entry: `{"kind":"metric","name":"door","value":0,"ts":1717689600000000000}`.
> porta `internal/telemetry/parse.go` reads `raw["ts"]` (ns) when present, falls back to
> ingest time when absent. **Superseded:** the device has no synced clock and porta stores ts
> verbatim as seconds, so ns is wrong on both counts — see the revision above.
