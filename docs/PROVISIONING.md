# Provisioning & flashing

How a node gets its firmware and its identity-to-gateway binding, and the hard-won gotchas
around doing it. For the happy-path walkthrough see [GETTING-STARTED.md](GETTING-STARTED.md);
this is the reference + troubleshooting.

## The model: address-free envelope, flash-time provisioning

The supervisor firmware **envelope carries no WiFi or gateway address**. The gateway address
is provisioned at **flash time** into the device config as a nested group
`firmware.config["porta"]` (`gateway.host` + optional `gateway.port`, default 6969). The
supervisor resolves it strictly at boot (`src/gateway_config.toit`):

> **No fallback.** If the porta group is absent, the node prints a diagnostic and
> deep-sleeps — it never polls a guessed address. An unprovisioned node is intentionally
> inert. (This is a deliberate divergence from a constant-fallback design: there is no
> meaningful default gateway address.)

WiFi credentials are provisioned the same way (the `wifi` group: `wifi.ssid` / `wifi.password`).

## Build the envelope

```bash
bash host/build-envelope.sh
```

> ⚠ **Delete stale artifacts first** — the script reuses an existing envelope:
> ```bash
> rm -rf build && bash host/build-envelope.sh
> ```

The envelope (and the supervisor snapshot/image) are written to the gitignored `build/`
directory. It is SDK-matched to [`host/SDK_VERSION`](../host/SDK_VERSION). It is the firmware
only; the address comes at flash time.

## Flash + provision: `nodus flash`

```bash
nodus flash --port /dev/ttyUSB0 \
  --ssid <ssid> --psk <psk> \
  --gateway 192.168.0.176 -v
```

`nodus flash` (see [CLI.md](CLI.md#nodus-flash)) recompiles the supervisor from
`src/supervisor.toit`, fetches the SDK-matched envelope, writes the WiFi + porta groups into
the device config, and flashes over serial. It is the supported provisioning channel; under
the hood it uses the firmware tool's `flash --config <device.json>` (the `device.json` has the
`wifi` and `porta` groups). Keep real values in the gitignored [`secrets.md`](secrets.md).

## ⚠ Gotchas

- **`jag flash` overwrites device config and drops baked properties.** A node flashed with
  `jag flash` (or with an address baked via `property set`) boots **unprovisioned**. Provision
  through `nodus flash` (or the firmware tool's `flash --config`), not `jag flash`. This is
  exactly why the envelope is address-free and the address is a flash-time `--config` group.

- **NVS survives a reflash.** `nodus flash` only rewrites firmware + device config — it
  **preserves** the node's NVS state: the installed-app **inventory** and the **power-mode**.
  So a reflashed node comes back with its payloads already installed (no redeploy) and its
  always-on/deep-sleep mode intact. (RTC scheduler state — last-poll/wake-count — is *not*
  preserved across a cold flash; that's fine, it self-heals.)

- **Supervisor changes need a reflash to take effect.** `src/` is firmware; deploying a
  payload does not update the supervisor. See [CONTRIBUTING.md](CONTRIBUTING.md#-reflash-after-supervisor-changes).

- **Reflashing both nodes.** After a merged supervisor change, reflash each physical node over
  USB. Changes are additive/backward-compatible by convention, so old firmware keeps working
  until you do.

## What persists where

| State | Store | Survives reflash? | Survives deep-sleep? |
|---|---|---|---|
| Installed-app inventory | NVS `"porta"` | ✅ | ✅ |
| Power-mode, poll-interval, console, config blob | NVS `"porta"` | ✅ | ✅ |
| `reboot_commanded` marker | NVS `"porta"` | ✅ | ✅ (one-shot) |
| WiFi + gateway address | device config | rewritten by `nodus flash` | ✅ |
| Last-poll time, wake count | RTC user memory | ❌ (cold flash) | ✅ |
| Telemetry buffer | RAM | ❌ | ❌ |
| Node id | derived from MAC | ✅ (no storage) | ✅ |

## Verifying provisioning

After flashing, confirm the node reached the gateway:

```bash
porta scan                       # node shows online
porta device show -d <node>      # chip=esp32, the pinned sdk, recent last_seen
```

Serial shows the keeper resolving its gateway (`supervisor: polling <host>:<port>`). If you
instead see "gateway address not provisioned" followed by a deep-sleep, the porta group didn't
land — re-flash through `nodus flash` (not `jag flash`).
