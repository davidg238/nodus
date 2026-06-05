# Contributing / development workflow

How work gets done in this repo. For *what* the code does, see [ARCHITECTURE.md](ARCHITECTURE.md).

## Setup

- **Toit SDK** pinned at [`host/SDK_VERSION`](../host/SDK_VERSION) (`v2.0.0-alpha.192`). The
  device firmware and every payload image must be built with this exact SDK — an image is
  relocated per chip and must match the firmware's SDK.
- **Go** for the `tool/` dev tool.
- Invoke the **Toit skills** before writing Toit: `toit-conventions`, `toit-package`,
  `toit-jag-dev`, `toit-envelope`, `toit-exe`. They encode the house style and the build/run
  invocations.

## Host tests — the core discipline

The node library is designed so its logic is **host-testable**: pure decision functions
(reconcile, watchdog bookkeeping, reset mapping, config/inventory, codecs) are separated from
the I/O so they run with no hardware. There are **18 host suites** in `tests/` plus **2**
example suites in `examples/vindriktning/`.

Run one suite, or all of them, from the package root:

```bash
toit tests/<name>_test.toit                  # one suite
for t in tests/*_test.toit; do toit "$t"; done   # all node suites
toit examples/vindriktning/olympic_test.toit     # example suites
toit examples/vindriktning/window_test.toit
```

The Go tool has its own suite:

```bash
cd tool && go build ./... && go test ./... && go vet ./...
```

Keep new logic pure and add a `*_test.toit` suite for it. Anything that touches NVS, the
radio, TFTP, or RPC belongs behind a seam so the decision part stays testable. When changing
the supervisor, also confirm it analyzes/compiles clean (`toit compile -s ...`).

## Branch & merge convention

- One **single-purpose branch per change**, branched off `origin/master`.
- Merge with **`--no-ff`** (preserves the feature boundary), then delete the branch.
- Commit messages: conventional-commit style (`feat(...)`, `fix(...)`, `docs:`, `chore(...)`).
- Don't commit or push unless asked; branch first if you're on `master`.

## ⚠ Reflash after supervisor changes

Anything under `src/` is **device firmware**. A change there does **not** reach a node until
the node is **reflashed** — `nodus run`/deploy only ship *payloads*, not the supervisor.

After merging a supervisor change, reflash each node over USB:

```bash
bash host/build-envelope.sh           # rebuild the envelope (delete stale first — see PROVISIONING.md)
nodus flash --port /dev/ttyUSB0 --ssid <ssid> --psk <psk> --gateway <gw> -v
```

`nodus flash` preserves the node's NVS inventory + power-mode, so payloads survive the
reflash. Supervisor changes are additive/backward-compatible by convention, so old firmware
keeps working without the new behavior until you get around to reflashing. See
[PROVISIONING.md](PROVISIONING.md) for the flashing details and gotchas.

## Where things live

- `src/` — the node library (supervisor + services). Internal relative imports (`import .x`).
- `tests/` — host suites; import by package name (`import nodus.x show ...`).
- `examples/` — per-example sub-packages, each with a `path: ../..` dep on nodus.
- `tool/` — the Go dev tool (`nodus`).
- `host/` — firmware tooling (`build-envelope.sh`, `SDK_VERSION`).
- `docs/specs/`, `docs/plans/` — dated design specs and TDD implementation plans. New
  multi-step work gets a spec then a plan here before code.

## Secrets

Never inline real credentials (WiFi PSK, etc.) in tracked files — tests, plans, READMEs, or
commit messages. Use placeholders (`<ssid>`, `<psk>`) or fixtures (`test-ssid`, `test-psk`).
Real provisioning values live in the gitignored [`secrets.md`](secrets.md).

## Protocol changes

The wire protocol is owned by **porta** (`docs/PROTOCOL.md` in that repo). nodus conforms; it
does not define the command vocabulary, report schema, or TFTP resource names. A protocol
change is coordinated with porta first, then implemented node-side to match.
