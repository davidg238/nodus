# nodus

`nodus` (Latin "knot/node") is the node side of the porta/nodus pair: an on-device
loader/supervisor — "the keeper" — plus node services, packaged as a Toit package. The
keeper polls a gateway over UDP/TFTP, installs the delivered container image, runs it per
its declared lifecycle, deep-sleeps, and re-polls. It is one of potentially several node
implementations; the gateway (the **porta** repo) owns the wire protocol that every node
conforms to — see [porta's `docs/PROTOCOL.md`](https://github.com/davidg238/porta/blob/master/docs/PROTOCOL.md).

## Documentation

- [`docs/GETTING-STARTED.md`](docs/GETTING-STARTED.md) — end-to-end setup: run a porta gateway, flash a node, deploy a payload, observe telemetry. **New here? Start here.**
- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — the keeper lifecycle, module map, and how it relates to the gateway.
- [`docs/CLI.md`](docs/CLI.md) — the `nodus` dev-tool command reference (`run`, `monitor`, `panic`, `flash`, `mcp`).
- [`docs/WRITING-PAYLOADS.md`](docs/WRITING-PAYLOADS.md) — how to write a Toit app that runs under nodus (the three services, lifecycle, watchdog, testing).
- [`docs/PROVISIONING.md`](docs/PROVISIONING.md) — flashing, gateway provisioning, NVS survival, and the gotchas.
- [`docs/RELIABILITY.md`](docs/RELIABILITY.md) — the fault model: watchdogs, restart/abandon, reset attribution, panic capture.
- [`docs/CONTRIBUTING.md`](docs/CONTRIBUTING.md) — dev workflow: host-test discipline, branch/merge convention, reflash rule.
- [`tool/README.md`](tool/README.md) — the `nodus mcp` writable control plane (pod_deploy / telemetry_tail).
- [`examples/README.md`](examples/README.md) — what each example demonstrates and how to deploy it.
- [`docs/PANIC-REPORTING.md`](docs/PANIC-REPORTING.md) — how panics travel node → gateway.
- `docs/specs/` and `docs/plans/` — dated design specs and implementation plans (development history).
- `CLAUDE.md` — repo orientation for agents.

## Quickstart

(run from the `nodus/` directory)

Run one host test suite:

```bash
toit tests/<name>_test.toit
```

Run all node suites:

```bash
for f in tests/*_test.toit examples/*/*_test.toit; do toit "$f"; done
```

Build an example payload image (snapshot → relocated ESP32 image):

```bash
toit compile -s -o X.snapshot examples/<name>/<file>.toit
toit tool snapshot-to-image -m32 --format=binary -o X.bin X.snapshot
```

Build the supervisor firmware envelope:

```bash
bash host/build-envelope.sh
```

The SDK is pinned at `v2.0.0-alpha.192` (see `host/SDK_VERSION`); payload images and the
device firmware must be built with that same SDK.
