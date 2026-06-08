# Node config ownership + `set-mode` — design

- **Date:** 2026-06-08
- **Status:** Design approved in brainstorm; not yet planned/implemented. **Cross-repo (needs porta coordination).**
- **Supersedes:** the 2026-06-07 boundary decision ("fleet ops stay on porta"). That decision explicitly allowed a *deliberate redraw*; this is it.

## 1. Problem

Two unrelated symptoms exposed one missing concept — **the node has no coherent, owned configuration surface.**

1. The deep-sleep awake windows `OBSERVE` (5 s) and `MAX-AWAKE` (20 s) are **hard-coded constants** in `supervisor.toit` (lines 42, 44) — not tunable per node. A door sensor's settle window and a battery node's awake bound are the same frozen 5/20 s.
2. Node config that *is* mutable is scattered and incoherently owned: `set-power-mode` and `set-poll-interval` are over-the-wire commands fronted by **porta's** UI; `max-offline` and node `rename` are **porta-side** values; the same cadence number wears **three names** (NVS `poll_interval_s`, health `report_interval`, and conceptually `max_asleep_s`).

We want a node to be **provisioned once over USB (wifi + gateway), then configured entirely remotely from nodus-cli, and never physically touched again** (nodes may be 200 ft away / battery / behind a reed switch).

## 2. The agreed model

**Ownership (the boundary redraw).** nodus-cli is the **sole origin of user input** for node configuration. Except the initial USB flash (wifi + gateway address — no good remote bootstrap exists), nodus-cli reaches nodes **only via porta's command queue**. porta **owns, transports, and stores** the wire command vocabulary (`PROTOCOL.md` — required because porta drives *heterogeneous* node types) and **relays** commands, but **exposes no UI for user input**. The human-facing surfaces currently on porta — `set-power-mode`, `set-poll-interval`, `max-offline`, `rename` — are **removed from porta and rebuilt in nodus-cli**.

> Honest framing: porta is not literally "read-only" — it is unavoidably the mutation broker (it accepts, stores, and serves config commands; a sleeping node talks only to its gateway). What changes is that **porta's own CLI/UI originates no config** — nodus-cli does. porta still defines + carries the vocabulary.

**Transport reality.** nodus-cli → porta API → porta command queue → node polls `commands?id=`. There is no side channel; nodus-cli cannot reach a node directly.

## 3. Verbs

### 3.1 `set-mode` (atomic, new)

A node's power mode is **one declaration**, so it is **one atomic wire command** — not a fan-out to `set-power-mode` + `set-poll-interval` + a new knob (which would reintroduce partial-apply failure into the most safety-critical operation).

```
set-mode { mode: "deep-sleep", max_awake_s: <int>, max_asleep_s: <int> }
set-mode { mode: "always-on" }                # no cadence knob settable in v1
```

- The node applies it **atomically** (accept whole or reject whole) and echoes the resulting effective config (§4).
- Supersedes `set-power-mode` and `set-poll-interval` (those verbs retire; their CLI surfaces never existed in nodus and won't).

CLI surface:
```
nodus mode always-on  -d vin
nodus mode deep-sleep -d door --max-awake 5 --max-asleep 300
```

### 3.2 `set-name` (new)

Node naming moves off porta and out of firmware (baked identity is too rigid; rename is rare but must be possible remotely). The **node** becomes the source of truth for its own name (stored in NVS), echoed in its config (§4); porta **mirrors** it for display.

```
set-name { name: <string> }
nodus rename --device <mac> --name <new-name>
```

### 3.3 Telemetry stays a separate grammar

`set-mode` is **control-plane only**. Telemetry cadence/policy is a *different* grammar — already begun as the existing `set-forward` (per-stream `every_s`) verb — and the future "formal telemetry service" extends **that** surface, **never** `set-mode`. Its nodus-cli home is a distinct `nodus forward …`/telemetry surface, not `nodus mode`.

## 4. Effective-config echo (the keystone)

The node must declare its own effective config so porta can **display** it (read-only) and **derive** liveness. To stay frugal on the wire (ESPnow/Thread MTUs), config does **not** travel every report.

- **Echoed only on (a) cold boot and (b) any config change.** Nothing in between.
- porta **persists the echo to sqlite** as the cached current state.
- The on-change echo **is** the convergence ack (§5).
- **Boot-echo heals drift** after a reflash/reset (porta's cache would otherwise go stale).
- Steady-state reports carry only liveness/health + telemetry.

**Per-mode echo schema (each node declares only its native fields):**

| Field | deep-sleep | always-on |
|---|---|---|
| `mode` | `"deep-sleep"` | `"always-on"` |
| `max_awake_s` | ✅ awake-window bound | ❌ N/A (always awake) |
| `max_asleep_s` | ✅ sleep cap = its cadence | ❌ N/A (never sleeps) |
| `poll_interval_s` | ❌ (cadence *is* `max_asleep_s`) | ✅ control-plane cadence (60 s, fixed-but-reported v1) |
| `name` | ✅ | ✅ |
| `max_offline` | ❌ **never** | ❌ **never** — porta-derived |

No redundant fields: a deep-sleep node's cadence *is* `max_asleep_s`, so it doesn't also send `poll_interval_s`; an always-on node has no sleep, so it sends `poll_interval_s` instead.

**Naming discipline:** `poll_interval_s` = **control-plane** cadence (the `report?id=` PUT + `commands?id=` fetch round-trip). It is **not** telemetry cadence — the deprecated name `report_interval` is retired precisely because "report" reads as telemetry. Liveness *must* key off the control-plane heartbeat: a healthy ultra-low-power node could be silent on telemetry for hours while still checking in.

## 5. Convergence confirmation (default for config changes)

Because nodes are far away / asleep and the command path has a known lost-command edge (commands marked delivered on fetch, no redelivery), config changes **confirm by default** (not fire-and-forget like `run`):

1. nodus-cli enqueues `set-mode`/`set-name` via porta.
2. Node polls (up to one cadence later), applies, echoes effective config → porta writes sqlite.
3. nodus-cli polls porta until sqlite shows the new config matches → prints **converged ✓**, or **times out** with: *"not converged — node may be asleep; will apply on next poll."*

Atomic `set-mode` makes this a single match check (no partial state). The echo doubles as the ack, so this costs nothing beyond reading what porta already stores.

## 6. Liveness derivation (porta side)

`max_offline` is **retired, not moved** — nodus-cli never gets the knob. porta computes:

```
offline = k × cadence          k = 3 (porta-side policy constant)
cadence = (mode == "deep-sleep") ? max_asleep_s : poll_interval_s
```

- `k = 3` tolerates 2 consecutive missed check-ins (real-world: TFTP flaky under load, WiFi re-assoc can fail) before flapping offline.
- Worked examples: always-on (60 s) → 180 s; deep-sleep `max_asleep_s=900` → 45 min; future 4×/day node → 18 h (coarse but correct for ultra-low-power).
- Derived from fields porta already receives in the config echo; **no new every-report wire field.**

## 7. Supervisor changes (nodus side)

- De-hard-code `OBSERVE`/`MAX-AWAKE` → read `max_awake_s` from NVS (default to today's values if unprovisioned). Keep a pure, host-tested resolver.
- Store/read node `name` in the NVS `"porta"` bucket; include in the echo.
- Collapse the triple-named cadence to **one canonical `poll_interval_s`** (control plane); `max_asleep_s` is the deep-sleep *knob* that sets it.
- Apply `set-mode` atomically (validate whole, then write the NVS keys, then echo on the next report).
- Emit the effective-config echo on cold boot and after any config change; omit it from steady-state reports.
- `mode` remains runtime NVS state (the supervisor already branches on `power_mode`) — same supervisor, both modes, no firmware variant.

## 8. porta coordination (separate spec, their repo)

This design is **not shippable without porta work** — capture as a porta coordination spec:

1. **PROTOCOL.md:** define `set-mode` (atomic, fields per §3.1) and `set-name`; retire/deprecate `set-power-mode` + `set-poll-interval`; document the effective-config echo block + per-mode schema (§4).
2. **Ingest + persist** the config echo to sqlite (mode, knobs, name) as cached node state; surface read-only in the UI.
3. **Derive** `offline = 3 × cadence` (§6); remove the stored/settable `max_offline`.
4. **Remove UI/CLI origination** of `set-power-mode`, `set-poll-interval`, `max-offline`, `rename` — these now originate only in nodus-cli.

## 9. Scope

**v1 (this design):**
- Atomic `set-mode` (deep-sleep: `max_awake_s` + `max_asleep_s`; always-on: mode only).
- `set-name`.
- Boot + on-change config echo; porta persists; convergence-by-default.
- `offline = 3 × cadence` derivation; `max_offline` retired.
- Canonical `poll_interval_s` naming; de-hard-code awake windows.

**Parked (deliberately out; noted as future):**
- **Decoupled telemetry/data cadence** (e.g. wake every 15 min, ship data 4×/day). Requires **cross-sleep store-and-forward persistence** — the telemetry buffer is RAM-only and deep-sleep wipes it — and it trades away command latency + fine liveness. Belongs to a future telemetry-service config, never `set-mode`.
- **Always-on `poll_interval_s` settability** (v1 = fixed-but-reported 60 s).
- **Per-report config-generation stamp** (ETag self-healing for the lost-echo case). Boot+on-change echo covers the common drift; add only if drift is seen in practice.

## 10. Testing

- Pure host tests: `max_awake_s`/`max_asleep_s` resolver (NVS → effective windows, defaults when unprovisioned); per-mode echo-schema builder; `set-mode` atomic validate (reject partial/invalid).
- Supervisor: echo emitted on cold boot + on-change, omitted steady-state.
- nodus-cli: convergence poll loop (converges when porta reflects new config; times out cleanly when it doesn't); `nodus mode`/`nodus rename` arg validation.
- porta side (their suite): echo ingest→sqlite, `offline = 3 × cadence` derivation, UI shows config read-only.

## 11. Open items for the morning

- Confirm spec scope is right for **one** implementation plan, or split nodus-side vs porta-coordination into two plans.
- Decide whether `set-power-mode`/`set-poll-interval` are hard-removed or kept as deprecated aliases during transition (nothing is deployed depending on them → lean hard-remove for cleanliness; user said "I don't mind changing stuff").
- Pick the echo block's exact JSON shape/keys to byte-match porta's ingest (coordinate with portaClaude).
