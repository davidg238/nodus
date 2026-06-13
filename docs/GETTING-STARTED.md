# Getting started — end to end

This walks you from nothing to a real ESP32 node running a payload and reporting telemetry
through a **porta** gateway. It integrates the two repos: **porta** is the gateway (the
northbound authority that owns the wire protocol); **nodus** is the on-device supervisor
plus the `nodus` dev tool you drive it with.

```
   you ──nodus CLI──▶ porta gateway ──UDP/TFTP──▶ ESP32 node (nodus supervisor + payload)
        (HTTP :6970)        (poll :6969)
```

For *how* the node works internally, see [ARCHITECTURE.md](ARCHITECTURE.md); for every
`nodus` flag, see [CLI.md](CLI.md).

---

## 0. Prerequisites

- **Toit SDK** pinned at the version in [`host/SDK_VERSION`](../host/SDK_VERSION)
  (`v2.0.0-alpha.192`). Payload images and device firmware **must** be built with this exact
  SDK — an image is relocated per chip and must match the firmware's SDK. (See the toit-exe
  skill / install docs for getting the `toit` CLI.)
- **Go** (for building the `porta` and `nodus` binaries).
- The **porta** repo ([github.com/davidg238/porta](https://github.com/davidg238/porta))
  checked out locally — e.g. `git clone https://github.com/davidg238/porta` somewhere
  convenient.
- A **classic ESP32** board (Xtensa) on a USB serial port (`/dev/ttyUSB0`).
- WiFi the board and gateway share. Keep real credentials out of git — e.g. in a
  gitignored local file you read them from, never inlined into a tracked file.

---

## 1. Build & run the porta gateway

From the porta repo root:

```bash
go build -o porta ./cmd/porta
./porta serve --db porta.db
```

`serve` listens on **two** ports:
- `--port 6969` — UDP/TFTP, where nodes poll and fetch images.
- `--http-port 6970` — the operator HTTP surface (`/api/...` REST, `/mcp`, web). `0` disables it.

By default the HTTP listener only accepts RFC1918 / loopback / Tailscale CGNAT peers
(`--http-allow-cidr`). Leave it running in its own terminal.

> The `nodus` and `porta` CLIs both target the HTTP surface. Point them at the gateway with
> `--server <url>` or `$PORTA_SERVER` (default `http://localhost:6970`):
> ```bash
> export PORTA_SERVER=http://192.168.0.176:6970
> ```

---

## 2. Build the `nodus` dev tool

From the nodus repo's `tool/` directory:

```bash
cd tool && go build -o nodus ./cmd/nodus
```

Put `nodus` on your `PATH` (or call it by path). Run the rest of this guide from the **nodus
repo root** so source paths like `examples/hello/hello.toit` and `src/supervisor.toit`
resolve.

---

## 3. Build the supervisor firmware envelope

```bash
bash host/build-envelope.sh
```

This produces an SDK-matched firmware envelope containing the keeper, written to the
gitignored `build/` directory. The envelope carries **no** WiFi or gateway address — those
are provisioned at flash time (step 4).

> Rebuilding? Delete stale artifacts first — the script reuses an existing envelope:
> `rm -rf build && bash host/build-envelope.sh`

---

## 4. Flash & provision a node

With a blank (or reflashable) board on the serial port:

```bash
nodus flash --port /dev/ttyUSB0 \
  --ssid <ssid> --psk <psk> \
  --gateway 192.168.0.176 -v
```

`nodus flash` recompiles the supervisor from `src/supervisor.toit`, fetches the SDK-matched
envelope, and provisions WiFi + the gateway address (default gateway port `6969`). On a node
that was already provisioned, flashing **preserves the NVS inventory and mode** (it
only rewrites firmware + device config).

The node boots, joins WiFi, resolves its gateway config, and starts polling. If it's
unprovisioned it will instead print a diagnostic and deep-sleep — there is no fallback
address (see ARCHITECTURE.md §3).

---

## 5. Confirm the node checks in

From either CLI (porta-side commands shown here):

```bash
./porta scan                       # list nodes + online/last-seen
./porta device show -d <name|mac>  # detail: id, chip, sdk, reset, poll interval, apps
```

A node is selected by `-d`/`--device` (its friendly name or 12-hex-digit MAC id). Once it
appears `online` with `chip=esp32` and the pinned `sdk`, the keeper loop is working.

---

## 6. Deploy a payload

Deploy the trivial [`hello`](../examples/hello/) smoke payload:

```bash
nodus run examples/hello/hello.toit -d <node> --lifecycle run-once --trigger boot -v
```

`nodus run` SDK-guards the build against the node's reported SDK, compiles + relocates the
image, delivers it to porta, and enqueues a `run` command. The node fetches it over TFTP on
its next poll and starts it. (On a `deep-sleep` node, "next poll" is the next wake — be
patient, or set `always-on` per step 8.)

Verify it's installed:

```bash
./porta container list -d <node>
```

---

## 7. Observe telemetry & panics

```bash
nodus monitor -d <node> --follow            # tail all telemetry (2s poll)
nodus monitor -d <node> --kind metric --since 30m
nodus panic list -d <node>                  # recent panics, newest first
nodus panic show  -d <node>                 # decode the most recent (via jag decode)
```

Telemetry forwarding from the node is gated by the **console** flag — turn it on if rows
don't appear:

```bash
./porta device set-console on -d <node>
```

Try the fault-injection payloads to see the panic and watchdog paths:
[`oom`](../examples/oom/) (heap exhaustion → `kind:"panic"`) and
[`wedge`](../examples/wedge/) (silent run-loop payload → watchdog restarts).

---

## 8. Run an always-on node (run-loop daemons)

Duty-cycle (deep-sleep) is the default. A run-loop daemon such as
[`vindriktning`](../examples/vindriktning/) needs the node kept awake:

```bash
nodus mode always-on -d <node>
./porta device set-console on -d <node>
nodus run examples/vindriktning/vin.toit -d <node> \
  --lifecycle run-loop --trigger boot
```

The supervisor's always-on loop hot-starts/hot-swaps managed payloads each window without a
reboot, and a watchdog restarts ones that stop checking in (ARCHITECTURE.md §1 path B, §3).

You can also push per-app config down to a payload and watch it echo back (see
[`control-demo`](../examples/control-demo/)):

```bash
./porta device set <app> <key> <value> -d <node>   # e.g. control-demo target 42
```

---

## 9. (Optional) MCP control planes

- **porta** serves a **read-only** MCP endpoint at `http://<gateway>:6970/mcp` (fleet state)
  whenever its HTTP surface is up.
- **nodus** serves a **writable** MCP control plane (`pod_deploy` + `telemetry_tail`) — see
  [`../tool/README.md`](../tool/README.md):
  ```bash
  PORTA_SERVER=http://192.168.0.176:6970 nodus mcp --addr $(tailscale ip -4):7777
  ```

An agent typically connects to both: porta for reads, nodus for deploy actions.

---

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| Node never appears in `porta scan` | Wrong `--gateway` at flash time, WiFi creds wrong, or unprovisioned (node deep-sleeps without polling). |
| `no such column: chip` from porta | Gateway built from an old porta; rebuild from current `cmd/porta` (apisrv + chip/sdk columns). |
| `nodus run` refuses with an SDK mismatch | Build SDK ≠ node's reported SDK. Rebuild with the pinned SDK, or `--force` to override (not for production). |
| Telemetry rows don't show | Console forwarding is off — `porta device set-console on -d <node>`. |
| Deployed app doesn't start on a deep-sleep node | It applies on the next wake; or no trigger was set; or switch to `always-on`. |
| TFTP fetch times out under always-on load | Known flakiness; the command stays delivered (no auto-retry) — re-issue the deploy. |
