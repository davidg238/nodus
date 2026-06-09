# Node Lifecycle — Two Modes Side by Side

A companion to [`NODE-LIFECYCLE.md`](NODE-LIFECYCLE.md) that puts the two
power modes **next to each other** instead of one after the other, so the
shared spine and the real differences are readable at a glance. One
supervisor (`src/supervisor.toit`) runs both; `power_mode` (NVS) picks the path.

> Wide view — these diagrams are ~95 columns; best read full-width (e.g. 2560px).
> For the authoritative per-mode detail, time bounds, and config table, see
> [`NODE-LIFECYCLE.md`](NODE-LIFECYCLE.md). This file is the *comparison* view.

Legend for the centre gutter of the flow diagram:
`≡` same step · `≠` differs · `+` this mode only · `→` hand-off · `┃` divider.

---

## 1 · Duty-cycle timelines (stacked, shared t=0)

Both bars start at the same left origin. **Not to a common scale** — deep-sleep's
ASLEEP leg can be minutes (drawn compressed); always-on's sleep is a fixed ~60s.
The shape is the point: deep-sleep is *mostly off*, always-on is *mostly working*.

```
              t=0      5s            20s                                      max_asleep_s
              │        │              │                                       (e.g. 900s) │
              ▼        ▼              ▼                                                   ▼
 DEEP-SLEEP   ├─ AWAKE ┴──── ≤20s ────┤▒▒▒▒▒▒▒ DEEP-SLEEP · power off ▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒▒┤  ↺ reboot
              │ reboot→identify→poll  │        CPU + radio OFF — the battery-saving leg   │
              └ check-in ONCE ────────┘        cadence = max_asleep_s (= poll_interval_s)

              t=0                                   ~50s        60s
              │                                       │          │
              ▼                                       ▼          ▼
 ALWAYS-ON    ├──── WORK: poll + reconcile + flush ───┤░░ sleep ░┤  ↺ loop  (never powers off)
              │ ≤ POLL-CAP + FLUSH-CAP                 │ poll_int │
              └ re-polls EVERY loop ──────────────────┘  (60s)   └ link held open (net.open)
```

Same skeleton — **wake/boot → check-in → payloads → sleep** — but deep-sleep pays
a full reboot every cycle and powers the radio down; always-on keeps the link up
and just re-enters the loop.

---

## 2 · Shared prologue, then the fork

Every boot runs `main()` first — *both* modes. Identify, first check-in, then
`power_mode` decides whether `main` keeps going (deep-sleep) or calls
`run-always-on()` and never comes back.

```
┌───────────────────────────────────────────────────────────────────────────────────────────────┐
│  main()  —  runs on EVERY boot, in BOTH modes                                                 │
│    identify: mac→id · open NVS · load inventory · read poll_interval_s                        │
│    spawn telemetry provider  (200ms settle)                                                   │
│    poll-due?  → poll-and-reconcile   (first check-in + node_config echo)                      │
└───────────────────────────────────────────────────────────────────────────────────────────────┘
                                                │
                                          power_mode ?
                    deep-sleep ◄────────────────┴────────────────► always-on
                         │                                       │
                stay in main()                       run-always-on()  (never returns)
                (below, left column)                 (below, right column)
```

---

## 3 · Divergent bodies (side by side)

Equivalent steps share a row. Note the keystone: **`poll-and-reconcile` is the
same call in both** — deep-sleep runs it once per reboot (in the prologue),
always-on re-runs it every loop. Everything else is how each mode brackets it.

```
DEEP-SLEEP   —  stays in main()  (one wake)    ┃ ALWAYS-ON   —  run-always-on()  (never returns)
───────────────────────────────────────────────────────────────────────────────────────────────
(execution continues in main)                  ≠ watchdog-init(WD-TIMEOUT-MS = 165s)
                                               + net.open — one ref held for the loop's life
                                               + install WatchdogService provider
start run-once payloads                        ≡ start run-loop payloads (managed)
                                               + arm GPIO wakes · track handles

─────────────────────────── ONE awake window  vs  the forever loop ────────────────────────────

payload running?                               ≠ ╔═ loop forever ══════════════════════
  no  → sleep min_awake_s  (floor 5s)          ┃ ║ watchdog-reset   (feed HW watchdog)
  yes → with-timeout max_awake_s (20s)         ┃ ║ with-timeout POLL-CAP (30s):
        await run-once payload(s)              → ║   poll-and-reconcile   ◄ SAME as main()
                                               ┃ ║   drain→apply→reconcile→fetch→PUT report
                                               + ║ reconcile-managed (hot-start / stop)
                                               + ║ sweep-watchdog (restart wedged payloads)
flush telemetry (must-deliver subset)          ≡ ║ with-timeout FLUSH-CAP (20s): tele flush
                                               ┃ ║   gated by every_s  (data-plane cadence)
arm GPIO wakes (settled pin levels)            ┃ ║
esp32.deep-sleep(poll_interval_s)              ≠ ║ sleep poll_interval_s  (60s)
       ── POWER OFF ──                         ≠ ║       ── LINK STAYS OPEN ──
↺ next wake = FULL REBOOT                      → ╚═ ↺ loop (in-process — no reboot) ════
   (the reboot IS the loop)                    ┃
```

---

## 4 · At a glance

| | deep-sleep | always-on (run-loop) |
|---|---|---|
| **the loop** | the *reboot* — `main` runs once per wake | in-process `loop forever` in `run-always-on` |
| **setup cost** | paid EVERY wake (identify, NVS, inventory) | paid ONCE at boot |
| **WiFi link** | opened + torn down each wake | `net.open` held for the whole run |
| **check-in** | once per wake, in `main` prologue | every loop, `with-timeout POLL-CAP` |
| **power between** | `esp32.deep-sleep` — CPU+radio OFF | `sleep poll_interval_s` — link stays up |
| **watchdog** | none (reboot is the backstop) | HW watchdog, fed once/loop (`WD-TIMEOUT-MS=165s`) |
| **payloads** | `run-once`, awaited `min..max_awake_s` | `run-loop` managed, hot-start / sweep |
| **cadence knob** | `max_asleep_s` (= NVS `poll_interval_s`) | `poll_interval_s` (`ALWAYS-ON-POLL-S`, 60s, fixed v1) |
| **wake source** | duty timer OR early GPIO/event | n/a (always awake) |
| **liveness** | `offline = 3 × max_asleep_s` | `offline = 3 × poll_interval_s` (≈180s) |

> Source map and the config-variable table live in
> [`NODE-LIFECYCLE.md`](NODE-LIFECYCLE.md); this view doesn't duplicate them.
