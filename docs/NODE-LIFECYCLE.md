# Node Lifecycle & Power Modes

How a `nodus` node executes, annotated with the time bounds that govern it and
the config variables that set them. One supervisor (`src/supervisor.toit`) runs
**both** modes; `mode` (NVS) selects which path `main` takes.

- **deep-sleep** — `main` runs once per wake, then deep-sleeps. The reboot *is* the loop.
- **always-on (run-loop)** — `main` boots once and never returns; an in-process loop polls + supervises forever.

> For a **side-by-side** comparison of the two modes (stacked timelines + aligned
> execution flows), see [`node-lifecycle-2.md`](node-lifecycle-2.md).

> Naming discipline: a node's **control-plane cadence** (how often it checks in —
> fetch commands + PUT report) *is how long it sleeps between check-ins*:
> `max_asleep_s` in deep-sleep, `loop_sleep_s` in always-on. The data plane
> (telemetry) has its own separate cadence (`every_s`, set via `set-forward`) and
> is never folded into these knobs.

---

## Configuration variables

Everything the two diagrams reference. Names are aligned, so the **wire field ==
NVS key** for every stored field — full stop. `loop_sleep_s` is now a stored,
settable NVS knob (it was previously a compile-time const): default 60 s, capped at
`MAX-LOOP-SLEEP-S` = 600. Symbol convention: a `*-KEY` const holds the NVS key
*string* (`LOOP-SLEEP-KEY ::= "loop_sleep_s"`); a `DEFAULT-*` const holds a fallback
*value* (`DEFAULT-LOOP-SLEEP-S` = 60). The `loop_sleep_s` symbols + cap +
awake-window defaults live in `src/node_config.toit`; `DEFAULT-MAX-ASLEEP-S` lives in
`src/supervisor.toit`. The node echoes the mode-relevant subset back to the gateway
**on cold boot + on any config change**.

> **Apply-on-reboot (step 1).** A `set-mode` change to `loop_sleep_s` is stored
> immediately but the running always-on loop reads it **once at boot**, so the new
> cadence (and its watchdog budget) takes effect on the **next reboot** — issue a
> `reboot` command to apply it now. The config echo reports the *in-effect* value,
> not the freshly-stored one, so a node never claims a cadence it isn't yet running;
> the commanded-reboot wake **re-echoes** the now-in-effect config, so the gateway's
> view converges as soon as the change actually takes effect.
> (A later firmware step can re-read + re-arm live; it's gated on confirming
> `esp32.watchdog-init` is safe to re-call mid-run.)

| Wire field | NVS key | Internal symbol(s) | Meaning | Default | Set by |
|---|---|---|---|---|---|
| `mode` | `"mode"` | `MODE-KEY` (key); fallback const `POWER-MODE-DEEP-SLEEP` | `"deep-sleep"` \| `"always-on"` | `deep-sleep` | `set-mode` |
| `min_awake_s` | `"min_awake_s"` | `MIN-AWAKE-KEY` (key) · `DEFAULT-MIN-AWAKE-S` (default) | deep-sleep awake **floor** (settle window) | `5` | `set-mode` |
| `max_awake_s` | `"max_awake_s"` | `MAX-AWAKE-KEY` (key) · `DEFAULT-MAX-AWAKE-S` (default) | deep-sleep awake **ceiling** (payload-wait cap) | `20` | `set-mode` |
| `max_asleep_s` | `"max_asleep_s"` | `MAX-ASLEEP-KEY` (key) · `DEFAULT-MAX-ASLEEP-S` (default, `supervisor.toit`) | deep-sleep cadence = how long it sleeps | `30` | `set-mode` |
| `loop_sleep_s` | `"loop_sleep_s"` | `LOOP-SLEEP-KEY` (key) · `DEFAULT-LOOP-SLEEP-S` (default 60) · cap `MAX-LOOP-SLEEP-S` (600) | always-on loop **sleep** leg (full period ≈ work + this); read once at boot | `60` | `set-mode` *(applies on next reboot)* |
| `name` | `"name"` | `NAME-KEY` (key; `null` when unset) | node display name | *(unset)* | `set-name` |

Invariant enforced by `validate-set-mode` (atomic — whole command accepted or rejected):
**`0 < min_awake_s ≤ max_awake_s`** and **`max_asleep_s > 0`** (deep-sleep);
**`0 < loop_sleep_s ≤ MAX-LOOP-SLEEP-S`** when present (always-on; `loop_sleep_s` is
optional — omitted leaves the stored value / default).

Always-on graceful caps (seconds, `src/supervisor.toit` constants; bound the loop, feed the watchdog):

| Cap | Value | Bounds |
|---|---|---|
| `POLL-CAP-S` | 30 | one `poll-and-reconcile` (fetch + report) |
| `FLUSH-CAP-S` | 20 | one telemetry flush |
| `STOP-CAP-S` | 10 | awaiting a wedged payload's stop |
| `LINK-CAP-S` | 15 | (watchdog budget pad only — Approach A holds `net.open`) |
| `WD-MARGIN-S` | 30 | slack beyond worst-case feed gap |
| watchdog budget (ms) | **165 000** at default | runtime `watchdog-budget-ms loop_sleep_s …` = (`loop_sleep_s`+`15`+`30`+`10`+`20`+`30`) × 1000 — derived once at boot, never magic; `60 s → 165 000`, ceiling `600 s → 705 000` |

---

## Deep-sleep mode  (`mode = "deep-sleep"`)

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
    ├─────────────── AWAKE ────────────────────┼──────────────── ASLEEP ───────────┤
    │                                          │                                   │
    │  min_awake_s ≤ awake ≤ max_awake_s       │            max_asleep_s           │
    │     5s floor       20s ceiling           │         (NVS; default 30s)        │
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
 read max_asleep_s
   │
 gateway provisioned?  ──no──►  deep-sleep(max_asleep_s) ───────────────────► (re-wake)
   │ yes
 spawn telemetry provider                                      sleep 200ms (let it register)
   │
 ┌─ poll-due?  =  cold(empty inventory)  OR                    gate, no wait
 │   (now − last-poll) ≥ max_asleep_s ────────────────┐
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
 mode == always-on? ──yes──►  run-always-on()  (never returns — see below)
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
 esp32.deep-sleep(max_asleep_s)  ───────────────────────────► next wake
```

**Why two awake bounds?** `min_awake_s` is a *floor* — when there's nothing to
run, the node still stays awake briefly so a deferred event (a reed settling to
"closed") is captured before sleep. `max_awake_s` is a *ceiling* — when payloads
*are* running, the node waits for them but never longer than this, so a hung
payload can't drain the battery. The resolver clamps the floor to never exceed
the ceiling (`resolve-awake-windows`).

---

## Always-on (run-loop) mode  (`mode = "always-on"`)

Mains-powered. Boots once, holds the WiFi link open, and loops a supervised
"northbound window" forever. A hardware watchdog fed once per loop is the
whole-process backstop.

### Timeline (steady state)

```
  boot (once)        ┌──── loop window N ────┐   ┌──── window N+1 ───┐
    │                │                       │   │                   │
    ▼                ▼                       ▼   ▼                   ▼
    ├── setup ──┬────┼── work ──┬── sleep ───┼───┼── work ──┬─ sleep ┼─ ⋯ forever
    │           │    │  ≤POLL-CAP│  loop_     │   │          │ loop_  │
    │           │    │  +FLUSH-  │  sleep_s   │   │          │ sleep_s
    │           │    │  CAP      │  (60s)     │   │          │ (60s)  │
    │           │
    │  net.open (persistent link), watchdog-init(budget=165s @ 60s default),
    │  install WatchdogService, start run-loop payloads, arm wakes
    │
    └◄── window period = work(≤ POLL-CAP + FLUSH-CAP)  +  loop_sleep_s ──►
                                                          (the always-on cadence:
                                                           loop_sleep_s from NVS,
                                                           default 60s, read at boot)
```

### Execution flow (`run-always-on` — never returns)

```
 STEP                                                          TIME BOUND
 ─────────────────────────────────────────────────────────    ─────────────────────
 loop_sleep_s := NVS (default 60) · watchdog-init(budget)      budget = 165 000 ms @ 60s
 net.open  (one ref held for the loop's lifetime)              persistent (no re-assoc)
 install WatchdogService provider (holds payload handles)
 start run-loop payloads (managed) · arm GPIO wakes · track
   │
 ╔══ loop forever ═════════════════════════════════════════╗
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
 ║    (print / log / telemetry — independent of poll)      ║    NOT loop_sleep_s)
 ║    │                                                    ║
 ║  sleep loop_sleep_s  ───────────────────────────────────╫─► (NVS value read at boot,
 ║                                                         ║    default 60s)
 ╚═════════════════════════════════════════════════════════╝
```

**Watchdog budget is derived, not magic.** The watchdog is fed once per loop, so
its timeout must exceed the longest legitimate gap between feeds — a full window
sleep (`loop_sleep_s`) plus every per-step cap plus margin. The supervisor derives it
at boot from the stored cadence via the pure `node_config.watchdog-budget-ms` helper:
`(loop_sleep_s + LINK-CAP-S + POLL-CAP-S + STOP-CAP-S + FLUSH-CAP-S + WD-MARGIN-S) × 1000`
(`60 s → 165 000`; ceiling `MAX-LOOP-SLEEP-S` `600 s → 705 000`). A `set-mode` change to
`loop_sleep_s` re-derives the budget on the **next reboot** (step 1 / Option A), so a
longer cadence can never trip the watchdog.

**Control plane vs data plane.** Every loop the node *polls* (fetch commands +
report) once per `loop_sleep_s`. Telemetry *ships* on its own `every_s`
schedule inside the same loop — a node can be telemetry-silent for hours while
still checking in every 60s. Liveness must key off the poll cadence, never the
telemetry cadence.

---

## Liveness (derived on the gateway, not sent by the node)

The node **never** sends a `max_offline`. The gateway derives it from the cadence
it sees in the `node_config` echo:

```
 offline  =  k × cadence            k = 3   (tolerates 2 missed check-ins)
 cadence  =  deep-sleep ? max_asleep_s : loop_sleep_s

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
| Always-on per-step caps | `src/supervisor.toit` constants (`POLL-CAP-S` … `WD-MARGIN-S`) |
| `loop_sleep_s` knob + pure `watchdog-budget-ms` helper | `src/node_config.toit` |

> Design rationale and the cross-repo (porta) contract:
> `docs/specs/2026-06-08-node-config-ownership-design.md` and
> `docs/superpowers/plans/2026-06-08-node-config-ownership.md`.
