# Writeable always-on `loop_sleep_s` — design

> Status: spec (2026-06-09). Follow-on to the config-naming rename (`fbe1a64`).
> Cross-repo with **porta**. Implementation plan:
> `docs/superpowers/plans/2026-06-09-writeable-loop-sleep.md`.

## Problem

After the config rename, a node's check-in cadence is "how long it sleeps between
check-ins": **`max_asleep_s`** in deep-sleep, **`loop_sleep_s`** in always-on. The
deep-sleep knob is **settable** (via `set-mode`); the always-on one is a **fixed
compile-time const** (`LOOP-SLEEP-S = 60`, echoed reported-but-not-settable). That
asymmetry is the only thing keeping the config surface from being fully uniform:
today `loop_sleep_s` is the lone wire field with **no NVS key** (it isn't stored).

Goal: make `loop_sleep_s` settable on always-on nodes via `set-mode`, stored in
NVS, echoed, and convergence-confirmed — exactly like every other config knob.
End state: **every config field is wire == NVS and stored**; the const demotes to
a default.

## Why it was parked (the crux)

The **HW watchdog budget is derived from the loop sleep**. The watchdog is fed
once per loop iteration, so its timeout must exceed the longest legitimate feed
gap — a full loop sleep plus every per-step cap plus margin:

```
WD-TIMEOUT-MS = (LOOP-SLEEP-S + LINK-CAP-S + POLL-CAP-S + STOP-CAP-S + FLUSH-CAP-S + WD-MARGIN-S) × 1000
              = (60 + 15 + 30 + 10 + 20 + 30) × 1000 = 165 000   (supervisor.toit:73)
```

With a **const** sleep this is a compile-time const, and `esp32.watchdog-init`
runs **once** at `run-always-on` start (`supervisor.toit:371`). A *settable* sleep
means the budget must track the value, or a longer sleep would trip the watchdog
mid-window. This is the real work; the rest is plumbing.

## Design

### Symbols (new / changed)

| Symbol | Location | Value | Role |
|---|---|---|---|
| `LOOP-SLEEP-KEY ::= "loop_sleep_s"` | `node_config.toit` | — | NVS key (new) |
| `DEFAULT-LOOP-SLEEP-S ::= 60` | `node_config.toit` | 60 | default when unprovisioned (was `LOOP-SLEEP-S`) |
| `MAX-LOOP-SLEEP-S ::= 600` | `node_config.toit` | 600 | upper bound (caps the watchdog budget) |

`LOOP-SLEEP-S` (const 60) and the `LOOP-SLEEP` Duration in `supervisor.toit` are
**removed** — the value now comes from NVS each iteration, defaulting to
`DEFAULT-LOOP-SLEEP-S`.

### Validate / apply (`node_config.toit`)

- `validate-set-mode` always-on branch (currently `return null`): accept an
  **optional** `loop_sleep_s`. If present it must be an int with
  `0 < loop_sleep_s ≤ MAX-LOOP-SLEEP-S`; absent is fine (leaves the stored value
  or default). Atomic — reject the whole command on a bad value.
- `apply-set-mode` always-on branch (currently a no-op comment): if `args` carries
  `loop_sleep_s`, store `bucket[LOOP-SLEEP-KEY] = args["loop_sleep_s"]`.

### Supervisor (`supervisor.toit`)

- **Echo** (`poll-and-reconcile`, the `cadence-s` ternary ~`:279`): for always-on,
  read the stored value instead of the const —
  `cadence-s := mode == ALWAYS-ON ? (bucket.get LOOP-SLEEP-KEY --if-absent=: DEFAULT-LOOP-SLEEP-S) : max-asleep-s`.
- **Loop** (`run-always-on`, `:385`–`:409`): each iteration read
  `loop-sleep-s := bucket.get LOOP-SLEEP-KEY --if-absent=: DEFAULT-LOOP-SLEEP-S`
  and `sleep (Duration --s=loop-sleep-s)` (replacing `sleep LOOP-SLEEP`). A
  `set-mode` applied during a window thus takes effect **the next loop** — no
  reboot.
- **Watchdog** — see below.

### Watchdog budget — the decision

Three options; **recommend C**, with a spike that falls back to A.

- **A — derive once, apply-on-reboot.** Compute the budget from the *stored*
  `loop_sleep_s` at `run-always-on` start; `watchdog-init` once. Tight watchdog,
  but a sleep change only takes effect on the next reboot. Simplest; clunky for a
  live mains node you're retuning remotely.
- **B — fixed generous budget, live changes.** `watchdog-init` once from
  `MAX-LOOP-SLEEP-S` (the ceiling): `(600 + 15 + 30 + 10 + 20 + 30) × 1000 =
  705 000` ms. Any `loop_sleep_s ≤ MAX` is covered, so the loop can read + sleep
  the current value with no re-init. Simple and live, but the watchdog is **~4×
  looser** (705 s vs 165 s) even at the common 60 s cadence — a real regression in
  hang-detection.
- **C — track the value, re-init on change (recommended).** Each iteration read
  `loop_sleep_s`; when it differs from the last iteration's value, recompute the
  budget from it and `esp32.watchdog-init` with the new timeout, then feed + sleep.
  Watchdog stays **tight** (165 s at 60 s cadence) and loosens only when the
  operator deliberately raises the sleep. Live changes, no reboot. The one risk is
  whether `esp32.watchdog-init` is safe to call repeatedly mid-run — the plan's
  **first task is a spike to confirm that**; if it isn't, fall back to A (a
  one-line change: derive once at start, drop the per-iteration re-init).

Budget helper (pure, host-testable) lives in `node_config.toit`:
`watchdog-budget-ms loop-sleep-s/int link/int poll/int stop/int flush/int margin/int -> int`.

### Cap rationale

`MAX-LOOP-SLEEP-S = 600` (10 min) bounds the worst-case watchdog at ~12 min, keeps
the per-payload software watchdog as the fast path for payload hangs, and is
generous for always-on cadence tuning (telemetry has its own `every_s`; this is
only the control-plane check-in).

## CLI (`tool/cli/mode.go`)

`nodus mode always-on -d <node> [--sleep <dur>]`. `--sleep` is jag-style
(`60s`/`5m`); parsed via the existing `parseOptDurationSeconds`. When set, the
set-mode args carry `loop_sleep_s`; convergence then confirms on the
`loop_sleep_s` knob (the matcher already compares numeric config fields). Omitting
`--sleep` switches to always-on without touching the stored sleep (keeps current
or default).

## Cross-repo contract (porta — portaClaude fleshes)

- **Inbound `set-mode`** for always-on now accepts an optional `loop_sleep_s`:
  `{"mode":"always-on", "loop_sleep_s"?:int}` with `0 < loop_sleep_s ≤ 600`.
  porta validates the bound and relays it on the command queue (porta originates
  no config — it transports).
- **PROTOCOL.md**: document the always-on `loop_sleep_s` set-mode knob + bound.
- Echo parse + liveness already consume `loop_sleep_s` (done in the rename's porta
  change) — no change there.

## Scope

**v1:** settable always-on `loop_sleep_s` (NVS + bound + echo + CLI flag + porta
relay), watchdog tracking the value.

**Parked:** deep-sleep knobs (already settable); per-report config-generation
stamp; making `MAX-LOOP-SLEEP-S` itself configurable.

## Acceptance

- `nodus mode always-on -d N --sleep 5m` → `converged ✓`; porta shows
  `node_config.loop_sleep_s == 300`; the node's loop sleeps 300 s; watchdog budget
  recomputed to `(300+105)×1000 = 405 000` ms (Option C).
- `--sleep 0` / `--sleep 20m` (> cap) → rejected by `validate-set-mode` (and porta),
  command not applied.
- `nodus mode always-on -d N` (no `--sleep`) → switches mode, leaves the stored
  sleep unchanged.
- Host suites green; `validate-set-mode`/`apply-set-mode`/`watchdog-budget-ms`
  covered.
