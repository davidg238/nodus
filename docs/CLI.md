# `nodus` CLI reference

`nodus` is the development-machine tool for building, deploying, and observing nodus
nodes. It talks to a **porta gateway** over its HTTP API; the gateway in turn reaches the
nodes over UDP/TFTP. (Neutral fleet operations — listing nodes, rebooting, container
install/uninstall, etc. — live on the **`porta`** binary; node config — power mode and
rename — lives here, via [`nodus mode`](#nodus-mode) and [`nodus rename`](#nodus-rename).)

The binary is built from `tool/`. For everyday use, install it onto your `PATH` with
`cd tool && make install` (lands in `$(go env GOPATH)/bin` — make sure that's on your
`PATH`). Then run e.g. `PORTA_SERVER=http://<gw>:6970 nodus run …`.

> `make install` stamps the version (from `git describe`) into the binary, so
> [`nodus version`](#nodus-version) reports a real release. A plain
> `go build ./cmd/nodus` also works — it just falls back to the bare commit hash.

### `nodus version`

Prints the build version, the active Toit SDK (`toit version`), and the build date —
the `jag version` analog:

```
$ nodus version
Version:         v0.1.0
SDK version:     v2.0.0-alpha.192
Build date:      2026-06-07T22:18:59Z
```

The **Version** is `git describe`: on a tagged commit it is the tag (`v0.1.0`); between
releases it is `v0.1.0-3-g46dd106` (tag + commits-since + short hash), plus `-dirty` for an
uncommitted tree. **Cutting a release** = tag and (optionally) push:

```bash
git tag -a v0.1.0 -m "nodus 0.1.0"   # annotated tag on the release commit
cd tool && make install               # rebuild so `nodus version` shows it
```

## Global flag & environment

| | Value |
|---|---|
| `--server <url>` | porta server base URL (persistent — valid on every subcommand). |
| `$PORTA_SERVER` | Used when `--server` is not given. |
| default | `http://localhost:6970` |

Resolution order: `--server` → `$PORTA_SERVER` → `http://localhost:6970`.

Duration flags (`--since`) accept a bare integer (seconds) or an integer with a `s`/`m`/`h`/`d`
suffix, e.g. `30m`, `1h`, `7d`.

## Command tree

```
nodus                       [--server]
├── run <app.toit>          -d* --name --lifecycle --trigger --runlevel --force -v
├── mode <always-on|deep-sleep>  -d* --sleep --max-awake --max-asleep --min-awake
├── rename                  -d* --name*
├── monitor                 -d* --since --kind -f/--follow --no-decode
├── panic
│   ├── list                -d* --since --limit
│   └── show                -d* --since --id
├── flash                   --port --chip --sdk --ssid* --psk* --gateway* --supervisor -v
└── mcp                     --addr -v
```
`*` = required.

---

## `nodus run <app.toit>`

Compile a Toit app, relocate it to an ESP32 image, and deploy it to a node (the `jag run`
analog) via the porta control plane. Guards the build SDK against the node's reported SDK,
builds, delivers the image, and enqueues the run command.

| Flag | Type | Default | Req | Meaning |
|------|------|---------|-----|---------|
| `-d, --device` | string | — | ✅ | node name or MAC |
| `--name` | string | source file stem | | container name |
| `--lifecycle` | string | *(prompted)* | | `run-once` or `run-loop` |
| `--trigger` | string (repeatable) | *(prompted)* | | `boot`, `gpio-high=<pin>`, `gpio-low=<pin>`, `gpio-touch=<pin>`, `interval=<s>`, `install=<s>` |
| `--runlevel` | int | `3` | | container start order |
| `--force` | bool | `false` | | deploy even if build SDK ≠ node SDK (skips the SDK-mismatch refusal, not the unknown-identity block) |
| `-v, --verbose` | bool | `false` | | stream every underlying tool call |

```bash
PORTA_SERVER=http://192.168.0.176:6970 \
  nodus run examples/hello/hello.toit -d fwkb --lifecycle run-once --trigger boot -v
```

---

## `nodus mode <always-on|deep-sleep>`

Set the node's power mode. This is the atomic `set-mode` command — power mode is a
node-wide setting, configured separately from any deploy (never at `nodus run` time). The
command waits for the node to converge (its reported config matches) and confirms.

- **`always-on`** runs a continuous supervised loop. `--sleep` (optional) sets the loop
  sleep / control-plane check-in cadence (node default 60 s, max 600 s); omitted leaves the
  stored value. A change applies on the node's **next reboot** (the loop reads it at boot),
  so follow with a reboot to apply it immediately.
- **`deep-sleep`** requires both `--max-awake` and `--max-asleep` (the awake ceiling and
  the sleep cadence); `--min-awake` is optional (node default 5 s).

Durations are jag-style: a bare integer (seconds) or an integer with a `s`/`m`/`h` suffix
(e.g. `5s`, `5m`, `2h`).

| Flag | Type | Default | Req | Meaning |
|------|------|---------|-----|---------|
| `-d, --device` | string | — | ✅ | node name or MAC |
| `--sleep` | duration | node default `60s` (max `600s`) | | always-on loop sleep / check-in cadence |
| `--max-awake` | duration | — | ✅ (deep-sleep) | cap on awake time per wake |
| `--max-asleep` | duration | — | ✅ (deep-sleep) | deep-sleep cadence (sleep duration) |
| `--min-awake` | duration | node default `5s` | | awake floor per wake |

```bash
nodus mode always-on -d <node>
nodus mode always-on -d <node> --sleep 5m     # set the always-on check-in cadence
nodus mode deep-sleep -d <node> --max-awake 20s --max-asleep 5m
```

---

## `nodus rename`

Rename a node (the `set-name` command). Waits for convergence and confirms.

| Flag | Type | Default | Req | Meaning |
|------|------|---------|-----|---------|
| `-d, --device` | string | — | ✅ | node name or MAC |
| `--name` | string | — | ✅ | the new node name |

```bash
nodus rename -d <node> --name greenhouse-01
```

---

## `nodus monitor`

Print a node's telemetry over the API for a look-back window. With `--follow`, polls every
2 s and tails new rows. Panics are decoded via `jag decode` unless `--no-decode`.

| Flag | Type | Default | Req | Meaning |
|------|------|---------|-----|---------|
| `-d, --device` | string | — | ✅ | node name or MAC |
| `--since` | duration | `1h` | | look-back window |
| `--kind` | string | *(all)* | | filter to `log`, `metric`, or `panic` |
| `-f, --follow` | bool | `false` | | poll and tail new rows (2 s) |
| `--no-decode` | bool | `false` | | print raw panic blobs instead of decoding |

```bash
nodus monitor -d vindriktning-01 --since 30m --kind metric --follow
```

---

## `nodus panic list` / `nodus panic show`

Browse and decode node panics (`kind:"panic"` telemetry rows).

**`panic list`** — recent panics, newest first, as an ID/TIME/SUMMARY table.

| Flag | Type | Default | Req | Meaning |
|------|------|---------|-----|---------|
| `-d, --device` | string | — | ✅ | node name or MAC |
| `--since` | duration | `24h` | | look-back window |
| `--limit` | int | `20` | | max panics to show |

**`panic show`** — decode and print one panic (default: most recent in the window).

| Flag | Type | Default | Req | Meaning |
|------|------|---------|-----|---------|
| `-d, --device` | string | — | ✅ | node name or MAC |
| `--since` | duration | `24h` | | look-back window |
| `--id` | int64 | `0` *(most recent)* | | data_log id from `panic list` |

```bash
nodus panic list -d fwkb --since 7d --limit 50
nodus panic show -d fwkb --id 142
```

See [`PANIC-REPORTING.md`](PANIC-REPORTING.md) for how panics travel node → gateway.

---

## `nodus decode`

OS handler for the `[decode ↗]` links porta renders on `panic` rows in its web Logs
panel. Clicking a link opens a `nodus://decode?node=<id>&blob=<base64>` URL, which the
desktop hands to `nodus decode`; it decodes the blob with `jag decode` (resolving the
`.snapshot` by the embedded program UUID) and shows the trace.

```bash
nodus decode "nodus://decode?node=fwkb&blob=WyNV…"   # usually invoked by a click, not by hand
nodus decode --register                               # install the OS handler (one-time)
nodus decode --unregister                             # remove it
```

| Flag | Meaning |
|------|---------|
| `--register` | Install the `nodus://` scheme handler: writes `~/.local/share/applications/nodus.desktop` (with the **absolute** path to this `nodus` binary baked into `Exec=`, because GNOME/browser launches don't source your shell profile), then `xdg-mime default` + `update-desktop-database`. |
| `--unregister` | Remove the `.desktop` and refresh the database. |

**Display.** Run by hand in a terminal, it prints the trace to stdout. Launched by the
browser (no terminal attached), it shows a `zenity` window; if `zenity` is absent it writes
the trace to `/tmp/nodus-decode-<node>.txt` and posts a `notify-send`. The first click
triggers a one-time browser "Open nodus?" confirmation.

**Requirements.** `jag` on `PATH` and the matching `.snapshot` in the local jag cache —
i.e. decode on the box that built the image (`nodus run` retains the snapshot there).
Linux/X11 only. If there is no local snapshot, it shows the raw blob plus a
`jag decode <blob>` hint instead.

---

## `nodus flash`

Flash and provision a **blank ESP32** over serial: installs the supervisor firmware and
provisions WiFi credentials + the gateway address. Recompiles the supervisor from source
and fetches an SDK-matched envelope. Preserves existing NVS inventory + mode when
reflashing a provisioned node.

| Flag | Type | Default | Req | Meaning |
|------|------|---------|-----|---------|
| `--port` | string | `/dev/ttyUSB0` | | serial port |
| `--chip` | string | `esp32` | | target chip |
| `--sdk` | string | local `toit version` | | SDK version |
| `--ssid` | string | — | ✅ | WiFi SSID |
| `--psk` | string | — | ✅ | WiFi password |
| `--gateway` | string | — | ✅ | gateway `host[:port]` (default port 6969) |
| `--supervisor` | string | `src/supervisor.toit` | | supervisor source to compile |
| `-v, --verbose` | bool | `false` | | stream every underlying tool call |

```bash
nodus flash --port /dev/ttyUSB0 --ssid <ssid> --psk <psk> --gateway 192.168.0.176 -v
```

> Keep real credentials out of version control — see `docs/secrets.md` (gitignored).

---

## `nodus mcp`

Serve the writable MCP control plane (`pod_deploy` + `telemetry_tail`) over Streamable
HTTP, bound to the Tailscale tailnet. Full reference: [`../tool/README.md`](../tool/README.md).

| Flag | Type | Default | Req | Meaning |
|------|------|---------|-----|---------|
| `--addr` | string | `100.64.0.1:7777` | | tailnet listen address `host:port` |
| `-v, --verbose` | bool | `false` | | stream every underlying tool call |

```bash
PORTA_SERVER=http://192.168.0.176:6970 nodus mcp --addr $(tailscale ip -4):7777
```
