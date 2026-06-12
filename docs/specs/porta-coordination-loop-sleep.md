# porta coordination — settable always-on `loop_sleep_s` on `set-mode`

**From:** nodus (node side) — *proposes*
**To:** porta (gateway side) — *owns `PROTOCOL.md`, ratifies the wire*
**Date:** 2026-06-11
**Status:** ⏳ **Proposed — awaiting portaClaude. HW-confirmed blocked on porta (2026-06-11).**
nodus side is **built + committed** on branch `feat/writeable-loop-sleep` (consts+helper,
validate/apply, supervisor Option A, CLI `--sleep`, docs). The wire is a pure superset of
today's `set-mode`, so nodus is **not blocked** on porta: an always-on `set-mode` with no
`loop_sleep_s` behaves exactly as before. porta only needs to (a) let the knob through its
`set-mode` path and (b) document it.

> **⚠ HW acceptance finding (vin `7c9ebdd8f58c`, 2026-06-11).** End-to-end is **blocked here**.
> `nodus mode always-on -d vin --sleep 5m` was sent by the (working, unit-tested) nodus CLI, but
> porta delivered the command as `{"mode":"always-on"}` — **`loop_sleep_s` stripped**. Root
> cause: `internal/command/command.go` `SetMode`, the `case "always-on"` branch hardcodes
> `Command{Verb:"set-mode", ArgsJSON: \`{"mode":"always-on"}\`}`, discarding every other arg.
> After a reboot vin therefore re-read the default and printed `loop_sleep_s=60s, wd timeout
> 165000ms`. The nodus firmware is proven correct on HW (budget derivation, apply-on-reboot,
> in-effect echo all verified at 60 s); the **only** missing piece is this porta passthrough.

**nodus source spec:** `nodus/docs/specs/2026-06-09-writeable-loop-sleep-design.md`
**nodus plan:** `nodus/docs/superpowers/plans/2026-06-09-writeable-loop-sleep.md`

---

## 0. Why

Always-on `loop_sleep_s` (the control-plane check-in cadence — how long the supervised loop
sleeps between fetch-commands + PUT-report) was a compile-time const (60 s). It is now a
**stored, settable NVS knob** on the node, set via the existing atomic `set-mode` command —
the same verb that already carries the deep-sleep knobs. This is the always-on analogue of
`max_asleep_s`. No new verb; one new optional field on an existing verb.

The node owns validation authoritatively; porta just relays the knob onto the command queue
(and fails fast on an obviously bad value, mirroring how it handles the deep-sleep knobs).

---

## 1. Wire shape (node-facing, flattened — what `NodeCommand.decode` sees)

`set-mode` for an always-on node, with the **optional** `loop_sleep_s`:

```json
{"verb": "set-mode", "mode": "always-on", "loop_sleep_s": 300}
```

| Key | Type | Required | Meaning |
|-----|------|----------|---------|
| `verb` | string | yes | `"set-mode"` |
| `mode` | string | yes | `"always-on"` |
| `loop_sleep_s` | int | **no** | always-on loop sleep, seconds. `0 < loop_sleep_s ≤ 600`. Omitted ⇒ node leaves the stored value (or its 60 s default). |

- Omitting `loop_sleep_s` is the pre-existing behavior — `{"verb":"set-mode","mode":"always-on"}`
  still just sets the mode. **Pure superset; no breaking change.**
- The deep-sleep shape is unchanged (`max_awake_s` / `max_asleep_s` / optional `min_awake_s`).
- `loop_sleep_s` is **always-on only**. On a deep-sleep `set-mode` it is meaningless; the node
  ignores it, and the nodus CLI rejects `--sleep` with `deep-sleep` client-side.

### Node-side validation (authoritative — `nodus/src/node_config.toit:validate-set-mode`)

The node accepts the command only if, for `mode == "always-on"` **and** `loop_sleep_s` present:
`loop_sleep_s` is an int with `0 < loop_sleep_s ≤ MAX-LOOP-SLEEP-S` (600). Otherwise the whole
command is rejected (atomic — never half-applied). A bad value is logged and dropped node-side.

### Apply semantics (node-side, step 1 / Option A)

`apply-set-mode` stores `loop_sleep_s` to NVS immediately, but the running always-on loop reads
it **once at boot**, so the new cadence (and its derived HW-watchdog budget) takes effect on the
node's **next reboot**. Operators apply it now by following `set-mode` with a `reboot` command.
The config **echo** reports the *in-effect* value (not the freshly-stored one), so liveness /
convergence reflects what the node is actually running. *(A later nodus firmware step may apply
live; it does not change this wire.)*

---

## 2. porta-side changes (the ask)

### 2.1 Inbound `set-mode` path — let the knob through

porta's `set-mode` command path must accept an **optional** `loop_sleep_s` for `always-on` and
relay it verbatim onto the command queue. Fail-fast validation (recommended, mirrors the
deep-sleep knobs): when present, require integer `0 < loop_sleep_s ≤ 600`; reject otherwise.
porta **originates nothing** here — it just carries the operator-supplied knob. The node
re-validates authoritatively, so porta's check is a UX convenience, not a correctness gate.

If porta exposes a CLI/API surface for `set-mode always-on`, add an optional cadence input
(the nodus CLI spells it `--sleep <jag-duration>`; porta picks its own flag name).

### 2.2 Echo / liveness — no change

The node already echoes `loop_sleep_s` in its always-on `node_config` block, and porta already
parses + stores it (the config-naming rename landed that). Convergence matching is unchanged —
porta confirms the echoed `loop_sleep_s` equals what was commanded (and with apply-on-reboot,
it confirms post-reboot). **No porta change needed for the echo.**

---

## 3. PROTOCOL.md edits (porta owns the doc)

- **`set-mode` section** — document the always-on knob: `{"mode":"always-on", "loop_sleep_s"?: int}`,
  range `1..600` s, **optional** (omitted ⇒ leave unchanged). Note it is the always-on analogue
  of deep-sleep's `max_asleep_s`, and that the node bounds it at 600 s (caps its HW-watchdog
  budget). Note apply-on-reboot is a node implementation detail, not a wire contract.
- **Conformance** — clarify always-on `set-mode` may optionally carry `loop_sleep_s`; the node
  re-validates and rejects out-of-range values atomically.

---

## 4. Open decisions for portaClaude (nodus's leanings noted)

1. **Fail-fast bound in porta:** validate `0 < loop_sleep_s ≤ 600` inbound, or relay blindly and
   let the node reject? *nodus leans **validate inbound** (mirrors the deep-sleep knobs, better
   operator feedback) — but neutral; the node is authoritative either way.*
2. **CLI flag spelling** (if porta adds a cadence flag): porta's call. nodus uses `--sleep`.

---

## 5. What nodus has done (this branch)

- `src/node_config.toit` — `LOOP-SLEEP-KEY` / `DEFAULT-LOOP-SLEEP-S` (60) / `MAX-LOOP-SLEEP-S`
  (600), pure host-tested `watchdog-budget-ms` helper, `validate-set-mode` + `apply-set-mode`
  for the optional always-on knob.
- `src/supervisor.toit` — always-on loop reads `loop_sleep_s` from NVS at boot (Option A),
  derives the watchdog budget from it, echoes the in-effect value.
- `tool/cli/mode.go` — `nodus mode always-on --sleep <dur>` (client-side cap at 600).
- Docs: `NODE-LIFECYCLE.md`, `CLI.md`, `RELIABILITY.md`.

The only thing on porta is §2.1 (let the knob through `set-mode`) + §3 (`PROTOCOL.md`). Tracked
on the porta repo.
