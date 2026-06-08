# nodus — show-and-tell narration script

Filled-in instance of `show-and-tell-template.md`. Audience: the Toit Discord
"show and tell". Goal: gauge interest. ~3.5 min screen recording (Kooha, 1080p).
Sibling to porta's video (`porta/docs/demo/porta-show-and-tell-script.md`) — keep
the same look/feel so the two feel like one series. porta's video ends by
promising "a decode handler on the node side"; this one pays that off.

> Tone: casual, fast, concrete, honest. Peer-to-peer, not a sales pitch.
> Bracketed lines are screen/action cues; quoted lines are spoken narration.
> **Strongest live moment:** wait for the decoded stack trace to pop on screen
> mid-sentence (beat 4) — that's the payoff; don't cut around it.
> **Before recording:** run the verify checklist at the bottom — the CLI and
> examples move.

**[0:00 — SCREEN: a terminal next to porta's fleet page; an ESP32 (the fw_keyboard
board, TFT visible) on the bench]**
"Quick show-and-tell — this is the companion to the porta video. That one was the
gateway; this is **nodus**, the *node* side. It's a generic Toit firmware plus a
small dev tool that flashes a board, points it at a gateway, runs containers on
it, and decodes its panics — all speaking porta's wire protocol. That's a real
ESP32 on my bench, and by the end it'll be checking into the gateway and handing
me back a decoded stack trace."

**[0:25 — SCREEN: `nodus --help`, then `src/supervisor.toit` briefly]**
"The one idea: the firmware is **generic**. No app baked in, no gateway address
compiled into it. Everything site-specific — your WiFi, the gateway's address —
is provisioned at *flash time* through a single config channel. So one firmware
image works for any node; the dev tool, `nodus`, is what turns a blank board into
*your* node."

**[0:50 — SCREEN: `nodus flash …` running, then cut to porta's fleet page]**
"[Run `nodus flash` against the board.] One command builds the supervisor
firmware, flashes it, and writes the WiFi and gateway config alongside it — same
`--config` channel the firmware reads at boot. [Let it finish, or cut the wait.]
It reboots, joins WiFi, and starts polling the gateway. [Switch to porta's fleet
page; wait for the node to appear.] — and there it is: a new node, online,
reporting its chip and SDK version. Blank board to fleet member, no code baked
in."

**[1:50 — SCREEN: porta's Logs panel → hover a `panic` row → `[decode ↗]` →
the decoded trace appears (terminal or a small window)]**
"Now the bit I think Toit folks will feel — and the thing porta's video promised
was coming. When a container panics, you get this base64 system message dumped to
serial: useless until you `jag decode` it against the *right* snapshot. [Hover the
`panic` row, point at the `[decode ↗]` link.] porta won't decode it — it has no
toolchain in it at all — so the link hands the blob to nodus. [Click it.] That
fires `nodus decode`: it reads the program UUID baked into the blob, finds the
matching snapshot in the local jag cache, and— [decoded trace pops] —there's the
real stack trace. The gateway stays language-neutral; I still get a readable
panic, one click from the web UI."

**[2:35 — SCREEN: `nodus run examples/clock/clock.toit …`, then the clock
rendering on the board's TFT]**
"And the things it runs are just normal Toit containers. [Run `nodus run` on an
example.] `nodus run` is the jag-run analog: it compiles, relocates the image for
the chip, ships it over TFTP, and the supervisor hot-starts it — no reboot.
[Clock appears on the bench board's screen.] The exact same path ships the
always-on air-quality sensor from the porta video — that's where those PM2.5
readings were coming from."

**[3:05 — SCREEN: full-screen this repo-topology slide]**
"Topology: nodus is a *separate repo* from porta. They only ever talk over UDP and
TFTP — neither imports the other. nodus owns the firmware and the dev tooling —
flash, run, monitor, decode; porta owns the protocol and the fleet view. It's
pinned to one SDK, classic ESP32, pre-1.0, a hobby project."

```
  dev box                        gateway                    node
  ───────                        ───────                    ────
  nodus CLI ───── HTTP :6970 ───▶ porta ◀──── UDP :6969 ───▶ ESP32
  flash · run ·                  Go + SQLite                 supervisor
  monitor · decode               + htmx + HTTP API           ("the keeper")
       │                                                     + Toit containers
       └─────────── USB flash (firmware + config) ──────────────▶

  porta ⇄ node planes:   commands ↓   ·   images ↓ (TFTP)   ·   telemetry ↑

  Two repos — nodus (firmware src/ + dev tool) and porta (gateway) —
  never import each other; coupled only over the wire.
```

**[3:25 — SCREEN: back to the board checking in / the decoded trace still up]**
"That's it. What I mostly want to know: is anyone else rolling their own Toit node
firmware plus tooling like this — or are you happy with Jaguar and Artemis? Would
a generic-firmware-plus-dev-tool approach be useful to you? Genuinely curious —
drop a comment, and I'm happy to share the repo."

---

## Verify before recording (the CLI and examples move)

**Commands / claims — confirm each against the current tree:**
- [ ] `nodus version` is current and `nodus` is on `PATH` (`v0.1.0` line shows).
- [ ] Flash flags: `nodus flash --port /dev/ttyUSB0 --ssid <ssid> --psk <psk>
      --gateway <gw-ip> -v` — re-check with `nodus flash --help`. (Provisions the
      `wifi` + `porta` config groups; gateway UDP poll is `:6969`, porta's HTTP
      API / fleet page is `:6970`.)
- [ ] Generic-firmware claim still holds: `src/supervisor.toit` reads the gateway
      from `firmware.config["porta"]` and WiFi from the `wifi` group — nothing
      baked. (Glance at `docs/specs/2026-06-03-gateway-config-design.md`.)
- [ ] Decode handler registered on the recording box: run `nodus decode --register`
      once; `xdg-mime query default x-scheme-handler/nodus` → `nodus.desktop`. The
      matching `.snapshot` must be in the local jag cache (decode on the box that
      built the image — `nodus run` retains it). Direct form if the link is fiddly:
      `nodus decode "nodus://decode?node=<id>&blob=<base64>"`.
      See `docs/CLI.md` §`nodus decode`.
- [ ] Example container = **clock** (visual, runs on the fw_keyboard TFT now) as
      primary; name-drop **vindriktning** (PM1006, always-on telemetry) as the
      porta-video callback. **Do NOT demo pid-faceplate** — it's branch-only and
      OOMs on the no-PSRAM fw_keyboard.

**Recording-flow decisions:**
- [ ] Live flash vs. pre-provisioned: a full `nodus flash` is slow and can fail on
      camera. Either pre-flash and make the *live* moment the node's first check-in
      landing on porta, or speed-cut the flash. Keep the **decode** (beat 4) as the
      one true live moment.
- [ ] Have a fresh panic ready for beat 4: either an existing `panic` row in
      porta, or generate one live with `nodus run examples/oom/oom.toit -d <node>
      --lifecycle run-once --trigger boot` and wait for the row.
- [ ] Single-board coherence: if the bench board is the one you flash in beat 3,
      sequence it as flash → check-in → `nodus run` the clock (beat 5) so you're
      not wiping a demo you already showed.

**Re-record trigger:** update when the `nodus` CLI surface, the flash flow, or the
chosen example changes (these move weekly).
