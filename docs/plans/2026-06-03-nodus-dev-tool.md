# nodus dev tool (`nodus run` / `nodus flash`) — cross-repo handoff plan

> **For agentic workers:** REQUIRED SUB-SKILLS: `superpowers:writing-plans` to expand
> each phase below into bite-sized TDD tasks, then `superpowers:subagent-driven-development`
> to execute. Use the **toit skills** (toit-exe, toit-conventions, toit-services,
> toit-envelope) for any Toit. This file is a *handoff* — a structural plan + exact port
> map — not yet a bite-sized task list. Produce the bite-sized plan from it.

**Goal:** Build the **`nodus` dev-machine CLI** (Go) — a peer to `jag` — that compiles,
relocates, deploys, flashes, and panic-decodes Toit payloads for porta nodes, built on the
public `porta/devsdk` library. This moves *all* Toit/jag-specific tooling out of the porta
gateway, completing porta's language-neutrality.

**Architecture:** New Go module at `nodus/tool/` importing `github.com/davidg238/porta/devsdk`
(`apiclient` for all gateway I/O, `exec` for narrated tool calls, `provision` for the
`firmware.config["porta"]` shape). The `nodus` binary offers `run` (compile → relocate →
deliver over the wire via the gateway API), `flash` (first-time serial provision), and panic
decode. Compile/relocate/flash stay client-side; the gateway is never touched by language
tooling. **Dependencies point one way: nodus imports porta; porta imports nothing from nodus.**

**Tech Stack:** Go 1.26 (`nodus/tool`), `porta/devsdk`, cobra; `toit` + `jag` on PATH at the
pinned SDK (`v2.0.0-alpha.192`, see `host/SDK_VERSION`); Toit for the firmware companion (already planned).

**Cross-repo references (read these; absolute paths):**
- Design spec (porta-owned): `~/workspaceToit/porta/docs/specs/2026-06-03-porta-devsdk-nodus-flash-design.md`
- devsdk contract: `~/workspaceToit/porta/docs/DEVSDK.md`
- Wire + panic contracts: `~/workspaceToit/porta/docs/PROTOCOL.md`, `~/workspaceToit/porta/docs/PANIC-REPORTING.md`
- The porta CLI being ported: `~/workspaceToit/porta/internal/portacli/{run,decode,panic,monitor,resolve,client}.go`
  and the toolchain `~/workspaceToit/porta/internal/toolchain/{build,sdk,retain}.go`.

---

## 0. Status of the nodus side (do NOT redo)

The firmware half of this work is **already covered by separate nodus plans** — this plan
does NOT re-plan it:

- **Panic capture — DONE.** `src/trace_service.toit` already forwards uncaught panics as
  `{"kind":"panic","text":<b64>}` telemetry (plan `docs/plans/2026-06-03-panic-capture.md`).
- **Gateway config (firmware companion) — PLANNED.** `docs/plans/2026-06-03-gateway-config.md`
  replaces the hardcoded `GATEWAY-HOST` with a `firmware.config["porta"]` read via the pure
  `src/gateway_config.toit` resolver, and bakes the address in `host/build-envelope.sh`.
  **Land that plan if not already landed** — `nodus flash` (C3 below) reuses its
  `firmware.config["porta"]` shape and its `build-envelope.sh` provisioning path.

**Contract note (resolved 2026-06-03):** `firmware.config["porta"]` is the nested group
`{"gateway.host": <string>, "gateway.port": <int>}` (dotted sub-keys). porta's
`devsdk/provision` now emits exactly this (`Gateway.PortaConfig()`, constants
`PortaConfigKey`/`GatewayHostKey`/`GatewayPortKey`) and the nodus `gateway_config.toit`
reader expects it. **These must stay byte-identical** — they are the wire contract.

---

## 1. Dependency setup (do first)

Create the Go module and wire the local devsdk dependency.

- `nodus/tool/go.mod` — `module github.com/davidg238/nodus/tool`, `go 1.26`.
- Require porta and point it at the local checkout until porta tags a release:

      require github.com/davidg238/porta v0.0.0
      replace github.com/davidg238/porta => ../../porta

- `go mod tidy` resolves devsdk + its deps (cobra, the MCP SDK is NOT pulled — devsdk only
  uses stdlib + the api types). Confirm `go build ./...` in `nodus/tool` compiles against
  `devsdk/{apiclient,exec,provision}`.
- Leave `host/capture_sink.go` alone — it is a module-less host-test helper; don't fold it
  into this module.

**Acceptance:** `cd nodus/tool && go build ./...` succeeds importing `porta/devsdk`.

---

## 2. Phase C2 — `nodus run` + neutral verbs + panic decode (parity port)

Port the Toit-specific porta CLI into `nodus/tool`. This is a **behavior-preserving port**:
the commands should behave exactly as today's `porta run` / `porta monitor` / `porta panic`,
just hosted in the `nodus` binary and reading the gateway over `devsdk/apiclient`.

### Port map (porta source → nodus/tool)

| porta source | port to | provides |
|---|---|---|
| `internal/toolchain/build.go` | `nodus/tool/build/build.go` | `Build(ex, appPath)` → image+snapshot (`toit compile --snapshot` + `toit tool snapshot-to-image -m32`) |
| `internal/toolchain/sdk.go` | `nodus/tool/build/sdk.go` | `SDKVersion(ex)`, `CheckSDK(node, active)` |
| `internal/toolchain/retain.go` | `nodus/tool/build/retain.go` | `RetainSnapshot(ex, snapPath)` (jag decode cache) |
| `internal/portacli/run.go` | `nodus/tool/run.go` | `runDeploy` + the `run` cobra command (verbatim logic; imports `devsdk/apiclient`+`devsdk/exec`+the ported build pkg) |
| `internal/portacli/decode.go` | `nodus/tool/decode.go` | `jagDecoder` (shells `jag decode`) |
| `internal/portacli/panic.go` | `nodus/tool/panic.go` | `panic list` / `panic show` |
| `internal/portacli/monitor.go` | `nodus/tool/monitor.go` | telemetry tail **with** the `kind:"panic"` decode hook |
| helpers in `internal/portacli/{client,resolve}.go` | `nodus/tool/` | `serverURL()` (`$PORTA_SERVER`/localhost:6970), `deviceFlag()`, selector plumbing |
| `internal/portacli/root.go` (subset) | `nodus/tool/main.go` | cobra root mounting `run`/`monitor`/`panic` (+ `--server`) |

Notes for the porter:
- The toolchain files already import `porta/devsdk/exec` (post-C1) — keep that import; only
  their *own* package path changes to `nodus/tool/build`.
- `run.go`/`monitor.go`/`panic.go`/`decode.go` already import `porta/devsdk/apiclient` and
  `porta/devsdk/exec` (post-C1) — keep those; swap the `internal/toolchain` import for the
  new `nodus/tool/build` package, and the `internal/portacli` helpers for local copies.
- Bring the porta unit tests too (`*_test.go` for run/decode/panic/monitor/build/sdk/retain)
  and keep them green — they are the parity proof.
- **Neutral verbs:** `nodus` needs `monitor` (telemetry tail) because the decode hook lives
  in it. `scan`/`device`/`log`/`ping`/`container` are neutral and stay on `porta`; `nodus`
  does NOT duplicate them (operator uses `porta` for neutral ops, `nodus` for Toit ops).
  Only port `monitor` because of its Toit-specific decode hook.

**Acceptance (C2):**
- `cd nodus/tool && go build ./... && go vet ./... && go test ./...` green (ported unit tests pass).
- Manual parity: with a `porta serve` running and a reported node, `nodus run app.toit -d <node> -v`
  compiles, relocates, delivers, and enqueues a run identically to the old `porta run`
  (compare against a porta checkout at the pre-removal commit). `nodus monitor -d <node> --follow`
  tails telemetry and auto-decodes `kind:"panic"` rows. `nodus panic list`/`show` work.
- Fold in the porta Phase-1 review nits while porting: **live `-v` streaming** (wire
  `cmd.Stdout/Stderr` through the Runner when verbose, instead of `CombinedOutput()` after
  the fact) and **validate deploy opts** (lifecycle/trigger syntax) *before* the multi-second compile.

---

## 3. Phase C3 — `nodus flash` (first-time serial provision) + verify firmware companion

The primordial duty: flash a blank ESP32 over serial and provision it (WiFi + gateway
address) so it then reaches porta over the wire. **Wrap existing tools; do not reimplement
esptool.** This builds on the already-planned gateway-config provisioning path.

### Command
`nodus flash --port /dev/ttyUSB0 --chip esp32 --ssid <s> --psk <p> --gateway <host[:port]> [--sdk <v>] [-v]`

1. **Resolve SDK + chip.** Default SDK = local `toit version` (via the ported `build.SDKVersion`);
   default chip = `esp32`.
2. **Fetch + cache the base envelope** `firmware-<chip>.envelope` from `toitlang/envelopes`
   keyed by `(chip, sdk)` (generalize the hardcoded download in `host/build-envelope.sh`;
   cache under the toit/jag cache dir, re-download only on miss).
3. **Assemble** the nodus boot-container envelope: compile `src/supervisor.toit` → `-m32`
   image → `toit tool firmware container install supervisor` (this IS `host/build-envelope.sh`’s
   recipe — reuse it).
4. **Inject `firmware.config`** — build a `device.json`:
   - `"wifi"`: `{"wifi.ssid": <s>, "wifi.password": <p>}`
   - `"porta"`: from `provision.ParseGateway(--gateway, 6969).PortaConfig()` →
     `{"gateway.host": …, "gateway.port": …}` (use `devsdk/provision`; do NOT hand-roll the keys).
5. **Flash over serial** via wrapped `jag flash <envelope> --exclude-jaguar --port <port> --config device.json`
   (the `--config` channel per design §5 + tools-toit §7; mirrors what the gateway-config
   plan bakes via `property set`). Narrate each step (apt-style; full transcript under `-v`).
6. **No porta API call, no identity seeding** (design §5): identity arrives on the node's
   first report; `nodus run` correctly blocks until then.

### The one open spike (do first in C3)
**`firmware.config["porta"]` injection mechanism** (design §7.1): confirm the
`jag flash --config device.json` (flash-time) channel surfaces the nested `porta` group at
runtime `firmware.config["porta"]` as a Map. The gateway-config plan’s Task 4 verifies the
*envelope `property set`* path; this verifies the *flash `--config`* path `nodus flash` uses.
If `--config` won’t take the nested object, fall back to `toit tool firmware property set`
on the assembled envelope (the build-envelope.sh path). Resolve before building the rest.

### Firmware companion (already planned — verify, don't re-plan)
Ensure `docs/plans/2026-06-03-gateway-config.md` is landed: `GATEWAY-HOST` replaced by the
`firmware.config["porta"]` read. `nodus flash`’s provisioning is the producer side of that
reader.

**Acceptance (C3, HW):** a blank ESP32 flashed with `nodus flash --port … --ssid … --psk …
--gateway 192.168.0.175` boots, joins WiFi, polls `192.168.0.175:6969`, and reports — then
appears in `porta device list` / `porta scan` with chip/sdk populated from its first report,
and `nodus run …` deploys to it.

---

## 4. Cross-repo coordination — porta-side removal (executed in PORTA, after C2 verified)

> This section is **porta-repo work** — a nodus-repo agent cannot do it. It is tracked here
> so the cross-repo move is complete. Sequence it **after** `nodus run`/`monitor`/`panic`
> are verified at parity, so there is never a capability gap (design §9, §6.1).

In `~/workspaceToit/porta`, on a branch:
- Remove `internal/toolchain/{build,sdk,retain}.go` and `internal/portacli/{run,decode,panic}.go`
  (+ their tests); drop the `run`/`panic` commands and the `monitor` panic-decode hook from
  `internal/portacli/root.go`/`monitor.go` (keep a plain neutral `monitor` if porta still
  wants telemetry tail without decode).
- Delete `docs/PANIC-REPORTING.md` from porta and **move it to `nodus/docs/`** (it is the
  Toit payload + jag-decode recipe). Reword `docs/PROTOCOL.md` so the `kind:"panic"`
  envelope stays (neutral) but points the *payload format + decode* at the node
  implementation (e.g. nodus’s PANIC-REPORTING.md) rather than hard-wiring jag.
- `devsdk/exec` stays in porta (it is neutral and now imported by nodus).
- **Acceptance:** `grep -rn "toit\|jag" --include=*.go porta/internal porta/cmd` finds no
  toolchain invocations; `go build/vet/test ./...` green; porta references no Toit/jag
  anywhere — the §6.1 neutrality goal is fully achieved.

---

## 5. How to execute this handoff

1. Land the gateway-config plan (§0) if not already landed.
2. `superpowers:writing-plans` → expand §1+§2 (C2) into bite-sized TDD tasks (the port is
   mechanical; the porta source + tests are your spec). Then §3 (C3) — write the spike as
   task 1, then the flash orchestration; use the toit skills for the envelope/flash steps.
3. `superpowers:subagent-driven-development` to execute, two-stage review per task.
4. Coordinate §4 with the porta side (ping the human / a porta-repo session) once C2 is
   verified — do not let porta remove `porta run` until `nodus run` is proven at parity.

## 6. Out of scope / deferred
- `nodus-st` (Smalltalk/nRF52840) tool — designed-for, not built.
- gw sidecars (porta stays neutral; design §6).
- Watch/dev-loop, chip auto-detect, OTA `set-gateway` (bench-provision keeps gw a flash-time value).
