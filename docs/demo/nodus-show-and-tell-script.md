# nodus — show-and-tell narration script (DRAFT)

Filled-in instance of `show-and-tell-template.md`. Audience: the Toit Discord
"show and tell". Goal: gauge interest. ~3.5 min screen recording (Kooha, 1080p).
Sibling to porta's video (`porta/docs/demo/porta-show-and-tell-script.md`) — keep
the same look/feel so the two feel like one series.

> DRAFT — verify every claim against the current nodus tool/firmware before
> recording (the CLI and examples move). Bracketed lines are screen/action cues;
> quoted lines are spoken narration. **Strongest live moment:** an actual flash
> or `jag decode` completing on screen mid-sentence — wait for it.

**[0:00 — SCREEN: a terminal + an ESP32 on the bench]**
"Quick show-and-tell. This is **nodus** — the *node* side of the porta setup I
[/someone] showed earlier. It's a generic Toit firmware plus a little dev tool
that flashes a board, points it at a gateway, runs containers on it, and decodes
its panics — all conforming to porta's wire protocol. Here's a real board."

**[0:25 — SCREEN: the nodus repo / `nodus --help`]**
"The one idea: the firmware is generic — no app baked in, no hardcoded gateway —
and everything site-specific (WiFi, the gateway address) is provisioned at flash
time through one config channel. So the same firmware image works for any node;
the dev tool, `nodus`, is what makes it yours."

**[0:50 — SCREEN: `nodus flash …` then the board booting + checking in]**
"[Flash a board / point it at the gateway], and it boots, joins WiFi, and starts
polling the gateway. [Cut to porta's fleet page] — there it is, showing up as a
node, reporting its chip and SDK. [Adjust to the actual flash/provision flow.]"

**[1:50 — SCREEN: trigger a panic, then `nodus decode …`]**
"Here's the bit Toit folks will feel. When a container panics, you normally get
this base64 system message dumped to serial — useless until you `jag decode` it
against the right snapshot. nodus wires that up: [click the decode link in
porta's web UI / run `nodus decode`], and it pulls the right snapshot from the
local cache and turns it into a real stack trace, right here. [Show the decoded
trace.]"

**[2:35 — SCREEN: an example container, e.g. the Vindriktning sensor or PID
faceplate]**
"And the things it runs are just normal Toit containers — here's [the
Vindriktning air-quality example / PID faceplate], installed and reporting
telemetry back up to the gateway."

**[3:05 — SCREEN: the repo topology — nodus next to porta, coupled over the wire]**
"nodus is a separate repo from porta — they only ever talk over UDP and TFTP,
never import each other. nodus owns the firmware and the dev tooling; porta owns
the protocol and the fleet view."

**[3:25 — SCREEN: back to the board reporting / decoded trace]**
"That's it. Is anyone else rolling their own Toit node firmware + tooling like
this? Would a generic-firmware-plus-dev-tool approach be useful to you, or are
you all happy with jag/Artemis? Curious to hear — happy to share the repo."

---

## Fill-in status (verify before recording)
- [ ] Exact `nodus` flash/provision command + the config-channel story
- [ ] The real panic-decode invocation (porta's `nodus://decode` link vs a direct
      `nodus decode` CLI) — see `nodus/docs/plans/2026-06-07-nodus-decode-handler.md`
- [ ] Which example container to demo (vindriktning / pid-faceplate / other)
- [ ] Confirm the firmware "generic + flash-time provisioning" claim matches
      current `src/supervisor.toit`
- [ ] Comparison tool to name in the ask (jag / Artemis)
