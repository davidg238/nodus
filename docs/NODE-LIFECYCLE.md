# Node Lifecycle & Power Modes

How a `nodus` node executes, annotated with the time bounds that govern it and
the config variables that set them. One supervisor (`src/supervisor.toit`) runs
**both** modes; `power_mode` (NVS) selects which path `main` takes.

- **deep-sleep** — `main` runs once per wake, then deep-sleeps. The reboot *is* the loop.
- **always-on (run-loop)** — `main` boots once and never returns; an in-process loop polls + supervises forever.

> For a **side-by-side** comparison of the two modes (stacked timelines + aligned
> execution flows), see [`node-lifecycle-2.md`](node-lifecycle-2.md).

> Naming discipline: the **control-plane cadence** (how often a node checks in
> with the gateway — fetch commands + PUT report) is `poll_interval_s` in both
> modes. The data plane (telemetry) has its own separate cadence (`every_s`,
> set via `set-forward`) and is never folded into these knobs.

---

## Configuration variables

Everything the two diagrams reference. NVS keys live in the `"porta"` flash
bucket (`src/node_config.toit`); the node echoes the mode-relevant subset back to
the gateway as the `node_config` block **on cold boot + on any config change**.

| Variable (wire / NVS key) | Internal symbol | Layer | Meaning | Default | Set by |
|---|---|---|---|---|---|
| `power_mode` | `POWER-MODE-KEY` | NVS | `"deep-sleep"` \| `"always-on"` | `deep-sleep` | `set-mode` |
| `min_awake_s` | `MIN-AWAKE-KEY` / `DEFAULT-MIN-AWAKE-S` | NVS | deep-sleep awake **floor** (settle window) | `5` | `set-mode` |
| `max_awake_s` | `MAX-AWAKE-KEY` / `DEFAULT-MAX-AWAKE-S` | NVS | deep-sleep awake **ceiling** (payload-wait cap) | `20` | `set-mode` |
| `max_asleep_s` | *(stored as `poll_interval_s`)* | NVS | deep-sleep cadence = how long it sleeps | — | `set-mode` |
| `poll_interval_s` | `POLL-INTERVAL-KEY` / `DEFAULT-POLL-S` | NVS | canonical control-plane cadence | `30` | `set-mode` (deep-sleep); fixed in always-on |
| *(always-on cadence)* | `REPORT-INTERVAL-S` → **rename pending** `ALWAYS-ON-POLL-S` | internal const | always-on loop period | `60` | not settable (v1) |
| `name` | `NAME-KEY` | NVS | node display name | *(unset)* | `set-name` |

Invariant enforced by `validate-set-mode` (atomic — whole command accepted or rejected):
**`0 < min_awake_s ≤ max_awake_s`** and **`max_asleep_s > 0`**.

Always-on graceful caps (seconds, `src/supervisor.toit` constants; bound the loop, feed the watchdog):

| Cap | Value | Bounds |
|---|---|---|
| `POLL-CAP-S` | 30 | one `poll-and-reconcile` (fetch + report) |
| `FLUSH-CAP-S` | 20 | one telemetry flush |
| `STOP-CAP-S` | 10 | awaiting a wedged payload's stop |
| `LINK-CAP-S` | 15 | (watchdog budget pad only — Approach A holds `net.open`) |
| `WD-MARGIN-S` | 30 | slack beyond worst-case feed gap |
| `WD-TIMEOUT-MS` | **165 000** | = (`60`+`15`+`30`+`10`+`20`+`30`) × 1000 — derived, never magic |

---

## Deep-sleep mode  (`power_mode = "deep-sleep"`)

Duty-cycled: awake just long enough to check in and service events, then asleep.
Two things can wake it — the **duty timer** (poll the gateway) or an **early
GPIO/event** (e.g. a door reed; service the event but *skip* the gateway poll,
because the cadence hasn't elapsed). `poll-due` (RAM `last-poll-us`, survives
deep-sleep) makes that call.

### Timeline (one duty cycle)

```
   wake                                   deep-sleep                              wake
    │                                          │                                   │
    ▼                                          ▼                                   ▼
    ├─────────────── AWAKE ───────────────────┼──────────────── ASLEEP ───────────┤
    │                                          │                                   │
    │  min_awake_s ≤ awake ≤ max_awake_s       │            max_asleep_s            │
    │     5s floor       20s ceiling           │       (= NVS poll_interval_s)      │
    │                                          │                                   │
    └◄──── short: settle / run payloads ──────►┘◄──── the long, battery-saving leg ►┘

         one duty cycle  ≈  awake (≤ max_awake_s)  +  max_asleep_s
```

### Execution flow (`main`, top to bottom — runs once per wake)

```
 STEP                                                          TIME BOUND
 ─────────────────────────────────────────────────────────    ─────────────────────
 wake (full reboot from deep-sleep; cause = wakeup-cause)
   │
 identify: mac→id, open NVS, load inventory,                   ~instant
 read poll_interval_s
   │
 gateway provisioned?  ──no──►  deep-sleep(poll_interval_s) ───────────────────► (re-wake)
   │ yes
 spawn telemetry provider                                      sleep 200ms (let it register)
   │
 ┌─ poll-due?  =  cold(empty inventory)  OR                    gate, no wait
 │   (now − last-poll) ≥ poll_interval_s ─────────────┐
 │ yes                                          no (early GPIO/event wake)
 │   │                                                │
 │  poll-and-reconcile:                                │   (gateway poll SKIPPED —
 │    drain commands → apply (set-mode/set-name/…)     │    just service the event)
 │    → reconcile → fetch/remove payloads              │
 │    → PUT report  (+ node_config echo if             │   ≤ link + TFTP round-trips
 │       cold OR config changed this wake)             │
 │   │                                                 │
 └───┴──────────────────────┬──────────────────────────┘
                            │
 power_mode == always-on? ──yes──►  run-always-on()  (never returns — see below)
   │ no
 start run-once payloads
   │
 ┌─ any run-once payload running? ───────────────┐
 │ no                                       yes  │
 │   │                                       │   │
 │  sleep min_awake_s                  with-timeout max_awake_s
 │  (settle FLOOR, default 5s)         await payload(s) (CEILING, default 20s;
 │   │                                  cap hit → log, proceed to sleep)
 └───┴───────────────────┬───────────────────────┘
                        │
 flush telemetry (must-deliver subset always; else per policy)   ≤ link + TFTP
   │
 arm GPIO wakes (from settled post-window pin levels)            ~instant
   │
 esp32.deep-sleep(poll_interval_s)  ───────────────────────────► next wake
```

**Why two awake bounds?** `min_awake_s` is a *floor* — when there's nothing to
run, the node still stays awake briefly so a deferred event (a reed settling to
"closed") is captured before sleep. `max_awake_s` is a *ceiling* — when payloads
*are* running, the node waits for them but never longer than this, so a hung
payload can't drain the battery. The resolver clamps the floor to never exceed
the ceiling (`resolve-awake-windows`).

---

## Always-on (run-loop) mode  (`power_mode = "always-on"`)

Mains-powered. Boots once, holds the WiFi link open, and loops a supervised
"northbound window" forever. A hardware watchdog fed once per loop is the
whole-process backstop.

### Timeline (steady state)

```
  boot (once)        ┌──── loop window N ────┐   ┌──── window N+1 ───┐
    │                │                       │   │                   │
    ▼                ▼                       ▼   ▼                   ▼
    ├── setup ──┬────┼── work ──┬── sleep ───┼───┼── work ──┬─ sleep ┼─ ⋯ forever
    │           │    │  ≤POLL-CAP│  poll_     │   │          │ poll_  │
    │           │    │  +FLUSH-  │  interval_s│   │          │ interval_s
    │           │    │  CAP      │  (60s)     │   │          │ (60s)  │
    │           │
    │  net.open (persistent link), watchdog-init(WD-TIMEOUT-MS=165s),
    │  install WatchdogService, start run-loop payloads, arm wakes
    │
    └◄── window period = work(≤ POLL-CAP + FLUSH-CAP)  +  poll_interval_s ──►
                                                          (the always-on cadence:
                                                           REPORT-INTERVAL-S, 60s)
```

### Execution flow (`run-always-on` — never returns)

```
 STEP                                                          TIME BOUND
 ─────────────────────────────────────────────────────────    ─────────────────────
 watchdog-init(WD-TIMEOUT-MS)                                  budget = 165 000 ms
 net.open  (one ref held for the loop's lifetime)              persistent (no re-assoc)
 install WatchdogService provider (holds payload handles)
 start run-loop payloads (managed) · arm GPIO wakes · track
   │
 ╔══ loop forever ════════════════════════════════════════╗
 ║  watchdog-reset (feed the HW watchdog)                  ║   resets the 165s budget
 ║    │                                                    ║
 ║  with-timeout POLL-CAP:                                 ║   ≤ POLL-CAP (30s)
 ║    poll-and-reconcile: drain commands → apply           ║
 ║    → reconcile → fetch/remove → PUT report              ║
 ║    (+ node_config echo on cold boot / config change)    ║
 ║    │                                                    ║
 ║  reconcile-managed (hot-start new / stop removed)       ║   ≤ STOP-CAP (10s) per stop
 ║  sweep-watchdog (restart wedged payloads)               ║
 ║    │                                                    ║
 ║  with-timeout FLUSH-CAP:                                ║   ≤ FLUSH-CAP (20s)
 ║    per-stream telemetry flush, gated by every_s         ║   (data-plane cadence,
 ║    (print / log / telemetry — independent of poll)      ║    NOT poll_interval_s)
 ║    │                                                    ║
 ║  sleep poll_interval_s  ────────────────────────────────╫─► (REPORT-INTERVAL-S, 60s;
 ╚═════════════════════════════════════════════════════════╝    rename pending ALWAYS-ON-POLL-S)
```

**Watchdog budget is derived, not magic.** The watchdog is fed once per loop, so
its timeout must exceed the longest legitimate gap between feeds — a full window
sleep (`poll_interval_s`) plus every per-step cap plus margin:
`WD-TIMEOUT-MS = (REPORT-INTERVAL-S + LINK-CAP-S + POLL-CAP-S + STOP-CAP-S + FLUSH-CAP-S + WD-MARGIN-S) × 1000`.
If you raise the always-on cadence or any cap, this recomputes automatically.

**Control plane vs data plane.** Every loop the node *polls* (fetch commands +
report) once per `poll_interval_s`. Telemetry *ships* on its own `every_s`
schedule inside the same loop — a node can be telemetry-silent for hours while
still checking in every 60s. Liveness must key off the poll cadence, never the
telemetry cadence.

---

## Liveness (derived on the gateway, not sent by the node)

The node **never** sends a `max_offline`. The gateway derives it from the cadence
it sees in the `node_config` echo:

```
 offline  =  k × cadence            k = 3   (tolerates 2 missed check-ins)
 cadence  =  deep-sleep ? max_asleep_s : poll_interval_s

   always-on  (60s)        → offline ≈ 180s   (3 min)
   deep-sleep max_asleep_s=900 → offline ≈ 2700s  (45 min)
```

Because the echo arrives only on boot + on-change, the gateway persists the last
value and re-derives between echoes; a cold-boot echo heals any drift after a
reflash.

---

## Source map

| Concern | Location |
|---|---|
| Mode select, deep-sleep flow, always-on loop | `src/supervisor.toit` (`main`, `run-always-on`) |
| Gateway round-trip (commands + report) | `src/supervisor.toit` (`poll-and-reconcile`) |
| Config keys, resolver, validate/apply, echo builder | `src/node_config.toit` |
| `node_config` echo block in the report body | `src/report.toit` (`build-report --node-config`) |
| Command decode (`set-mode`, `set-name`, …) | `src/node_command.toit` |
| Always-on caps + derived watchdog budget | `src/supervisor.toit` constants (lines ~40–77) |

> Design rationale and the cross-repo (porta) contract:
> `docs/specs/2026-06-08-node-config-ownership-design.md` and
> `docs/superpowers/plans/2026-06-08-node-config-ownership.md`.
