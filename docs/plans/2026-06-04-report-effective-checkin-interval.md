# Emit `health.report_interval` — effective check-in cadence (porta #14 companion)

**Status:** DONE (2026-06-05). Implemented exactly as planned: `build-report`
gained a required `--report-interval/int` (emitted as `health.report_interval`),
`poll-and-reconcile` computes the effective cadence (always-on → `REPORT-INTERVAL-S`,
else the reconciled `poll-interval-s`) at the one call site, and `report_test`
asserts both cases. 18/18 host suites green; supervisor analyzes + compiles clean.
porta side was already **done + merged** (branch `feat/report-interval-gauge`).
Remaining: reflash the always-on soak nodes so the gauge calibration fires (HW
acceptance for porta #14).

## Why

porta's per-node "next check-in" gauge mis-flags **always-on** nodes amber
("overdue") for roughly half of every report window. Root cause: porta predicted
the next check-in from the node's **poll-interval** (e.g. 30s), but an always-on
nodus node ignores poll-interval and reports every `REPORT-INTERVAL-S` (60s,
`src/supervisor.toit:47`). So porta expected 30s, the node delivered 60s → amber
for the 30→60s half of each window. porta could not know the real cadence — it is
a nodus-internal constant.

Fix: the node reports its **effective** check-in cadence; porta keys the gauge off
it (falling back to poll-interval when absent). porta now ingests this and
recalibrates the gauge — **until nodus emits the key, every node falls back to
poll-interval (today's behaviour), so this change is what removes the amber flap
on always-on nodes.**

## The protocol contract (already canonical in porta)

porta's `docs/PROTOCOL.md` §3 now documents one **additive, optional** field
inside the existing `health` object:

| Path | Type | Example | Meaning |
|------|------|---------|---------|
| `health.report_interval` | int (optional) | `60` | Effective check-in cadence in **seconds** — how often the node actually reports. Always-on → its report loop period; deep-sleep → its poll-interval. |

Additive + optional: a node that omits it still conforms; the gateway COALESCEs an
absent value so it never clobbers a previously-known cadence (same self-healing
pattern as `chip`/`sdk`/`reset`). Wire-compatible — no further gateway
coordination needed beyond what already shipped.

## The effective cadence (ground truth in nodus)

`build-report` is called from exactly one place: `poll-and-reconcile`
(`src/supervisor.toit:247`), which runs in **both** power modes:

- **always-on** (`run-always-on`, loops every `REPORT-INTERVAL` = `REPORT-INTERVAL-S` = 60s):
  effective cadence = **`REPORT-INTERVAL-S`**.
- **deep-sleep** (default; wakes, polls, deep-sleeps for `poll-interval-s`):
  effective cadence = **`poll-interval-s`** (the value already threaded through
  `poll-and-reconcile`).

The power mode is in NVS: `bucket.get POWER-MODE-KEY` (`POWER-MODE-ALWAYS-ON` vs
`POWER-MODE-DEEP-SLEEP`, `supervisor.toit:77-79`). `poll-and-reconcile` already has
both `bucket` and `poll-interval-s` in scope, so the cadence is a one-line compute
at the call site.

## The change

### 1. `src/report.toit` — add a `--report-interval/int` param to `build-report`

Put the value inside the `health` object (it is health/cadence metadata, not
firmware identity):

```toit
build-report inventory/Inventory --config/Map={:} --uptime-us/int --wakes/int \
    --reset/string --reset-code/int --report-interval/int -> ByteArray:
  apps := {:}
  inventory.apps.do: | name/string a/InstalledApp |
    apps[name] = {
      "crc": a.crc,
      "runlevel": a.runlevel,
      "lifecycle": a.lifecycle,
      "triggers": a.triggers.to-map,
    }
  return json.encode {
    "apps": apps,
    "config": config,
    "health": {
      "uptime_us": uptime-us,
      "wakes": wakes,
      "reset": reset,
      "reset_code": reset-code,
      "report_interval": report-interval,
    },
    "chip": system.architecture,
    "sdk": system.vm-sdk-version,
  }
```

Update the doc-comment to mention the new `health.report_interval` key.

### 2. `src/supervisor.toit` — compute + pass it at the one call site (~line 247)

In `poll-and-reconcile`, just before the `build-report` call:

```toit
    power-mode := bucket.get POWER-MODE-KEY --if-absent=: POWER-MODE-DEEP-SLEEP
    report-interval := power-mode == POWER-MODE-ALWAYS-ON ? REPORT-INTERVAL-S : poll-interval-s
    body := build-report inventory --config=(load-config bucket) --uptime-us=clock-us \
        --wakes=store.wakes --reset=reset --reset-code=reset-code --report-interval=report-interval
```

That's the whole functional change. (Note: `poll-interval-s` here is the value
already reconciled this wake — if a `set-poll-interval` arrived in the same drain,
the report carries the new cadence, which is correct.)

## Test

**File:** `tests/report_test.toit` — pass the new named arg in existing calls and
assert the key lands in `health`:

```toit
  obj := json.decode body
  health := obj["health"]
  expect (health.contains "report_interval")
  expect-equals 60 health["report_interval"]   // for a call passing --report-interval=60
```

Keep all existing assertions. Run the host suite the usual nodus way and confirm
green, plus `examples`/image builds still compile.

> **Invoke the Toit skills** (toit-conventions, toit-exe, toit-package) before
> editing — match nodus's terse `report.toit` / `supervisor.toit` style.

## Done / verify end-to-end

After this lands and the always-on soak nodes (`vin`, and any always-on `fwkb`)
reflash + report:
- The gateway node row populates `report_interval_s` (porta ingests best-effort).
- The porta web "next check-in" gauge on those nodes stays **green** through the
  whole window (label `every 60s · next ~Ns`) instead of flipping amber past 30s.
  That HW observation is the acceptance for porta #14.

## Scope / non-goals

- Only the one report field + its compute. No change to actual report timing,
  power modes, or the watchdog budget.
- porta does not interpret the value beyond gauge calibration (it never changes
  node behaviour from it).
