# nodus mcp — control plane (v1) design

**Status:** approved design (brainstorm), ready for implementation plan
**Date:** 2026-06-04
**Issue:** [nodus#2](https://github.com/davidg238/nodus/issues/2)
**Relates to:** `tool/` dev tool (`nodus run`/`monitor`/`flash`/`panic`), porta read-only `/mcp`, Artemis pod-spec format

---

## 1. Context & locked architecture

`nodus#2` gives the **nodus dev tool a writable MCP control plane** so an agentic LLM (on
a *remote* "Machine B") can drive **code → deploy → test → monitor on real hardware** that
hangs off "Machine A" (which holds the Toit toolchain `jag`+SDK, the source tree, and a
porta apiclient). porta keeps its existing read-only `/mcp`; nodus provides the writable
half. The two are complementary — the agent connects to **both** MCP servers.

The architecture was settled in the framing brainstorm (issue comments + memory
`nodus-mcp-control-plane`). This document specifies only the **v1 spec content**. The
locked, not-re-litigated decisions:

- **Two MCP surfaces.** porta `/mcp` = read-only fleet observability (toolchain-free,
  language-neutral, always-on, gateway-hosted). nodus MCP = writable deploy/control on the
  developer side. nodus MCP does **not** proxy porta's read tools.
- **Transport = LAN-served Streamable HTTP**, jast-gw-style, **Tailscale-secured** — not
  stdio (client and server are on different machines).
- **Source locality = Machine A's working tree.** The agent edits source on A (via the
  agent platform's own Tailscale SSH / remote-dev — *not* nodus's concern); nodus compiles
  the on-disk paths. No source-over-the-wire.
- **Deployment unit = the Artemis pod-spec *format*** (not Artemis's broker/OTA). porta
  stays authoritative; the existing reconcile + in-place hot-swap loop (PR #12, merged
  `b1a7be7`) converges the device.
- **transport ⊥ pods** — three layers (pod → reliable-delivery → link). ESPnow link and
  OTA-supervisor-update and image-diffing are explicitly **out of v1**.

---

## 2. Scope & non-goals (v1)

**v1 ships exactly two MCP tools:** `pod_deploy` and `telemetry_tail`. This is the
*thinnest* surface that proves the loop end-to-end:

> agent edits source on Machine A → `pod_deploy` → node converges → `telemetry_tail`
> confirms the new behavior.

**Deferred to v2** (all listed in the issue's candidate set): `run` single-container
shorthand, `reboot`, `container_install`/`container_uninstall`, `set_power_mode`,
`set_console`, `set_poll_interval`, `set_max_offline`, `name`, `set`, `flash`,
`panic_show`/`panic_list`, and any proxying of porta's six read tools.

**Non-goals (v1):**
- Declarative whole-node convergence — v1 deploy is **additive** (see §4).
- Synchronous deploy confirmation — v1 deploy is **fire-and-enqueue** (see §4).
- Bearer-token / OAuth auth — v1 relies on the **tailnet boundary** (see §6).
- OTA supervisor update, image diffing, ESPnow link.

---

## 3. Component boundaries

Three new packages + one refactor of an existing file. The MCP server is the only new
long-lived process; everything it does is a thin call into `deploy` / `apiclient`.

| Unit | Responsibility | Depends on |
|------|----------------|------------|
| `tool/pod` (new) | Parse + validate a pod YAML file into typed `Pod{Name, SDKVersion, Containers[]}`. Pure aside from reading the file. | `go.yaml.in/yaml/v3` (already transitive) |
| `tool/deploy` (new) | The build→Install core generalized over N containers. `Deploy(ex, client, sel, pod, force) → []ContainerResult{Name, CommandID, Size, Err}`. No printing. | `build`, `apiclient`, `exec` |
| `tool/mcp` (new) | MCP server: registers `pod_deploy` + `telemetry_tail`, marshals structured results/errors, owns transport + tailnet bind. Thin protocol adapter. | `pod`, `deploy`, `apiclient`, MCP go-sdk |
| `tool/cli/run.go` (refactor) | `runDeploy` becomes a single-container caller of `tool/deploy` (Approach A). External behavior unchanged. | `deploy` |

`tool/cli` also gains a `nodus mcp` subcommand that starts the server.

**Approach A (chosen):** extract the build→Install core out of `cli/run.go` into
`tool/deploy` returning structured per-container results. Both the MCP `pod_deploy` tool
and the (future v2) `nodus pod deploy` CLI become thin adapters over it; `cli/run.go`
becomes a single-container caller. Rejected: B (MCP calls `cli.runDeploy` directly — coupled
to `io.Writer` printing) and C (MCP shells out to the `nodus` binary — loses structured
errors, fragile parsing). A is the only option that yields the structured per-container
errors the issue requires, and sets up the `nodus pod deploy` CLI for free.

---

## 4. `pod_deploy` tool contract

**Input:**
```json
{ "pod_path": "examples/vindriktning/vin.pod.yaml", "node": "vin", "force": false }
```
- `pod_path` — path on Machine A's working tree (source-locality decision).
- `node` — porta selector (id or name), as used by `apiclient`.
- `force` — skip the SDK-match *refusal* (does **not** skip the unknown-identity block).

**Semantics: additive + fire-and-enqueue.**
- *Additive* — a pod installs/updates only the containers it lists; containers already on
  the node and not mentioned are left running. (Removal is a deferred explicit verb.) This
  maps directly onto the existing per-container `apiclient.Install` primitive — there is no
  whole-node goal-state replacement call.
- *Fire-and-enqueue* — `pod_deploy` compiles + enqueues installs and returns immediately
  with command IDs. The node converges on its own poll cadence via reconcile + in-place
  hot-swap (PR #12). The agent confirms convergence separately (porta read MCP /
  `telemetry_tail`).

**Behavior:**
1. Parse + validate pod (`tool/pod`).
2. **SDK guard, once:** read the node's reported SDK via `apiclient.NodeIdentity`. Unknown
   identity → hard refuse (`node_unknown_identity`). If the pod declares `sdk-version`, it
   must equal the host toolchain `build.SDKVersion`; mismatch → refuse unless `force`
   (`sdk_mismatch`).
3. **Per container, best-effort:** `build.Build(entrypoint)` → `apiclient.Install(sel,
   name, img, {Lifecycle, Runlevel, Triggers})` → retain snapshot for panic decode. One
   container's failure does **not** abort the others; each carries its own status.

**Output (structured):**
```json
{
  "node": "7c9ebdd8f58c",
  "containers": [
    { "name": "vin",  "status": "enqueued", "command_id": 42, "size": 67584 },
    { "name": "ctrl", "status": "failed",
      "error": { "code": "compile_failed", "message": "…", "detail": "toit stderr…" } }
  ]
}
```

Per-container `status ∈ {enqueued, failed}`. A tool-level error (e.g. `pod_invalid`,
`node_unknown_identity`) is returned as a structured error *instead of* the per-container
array, because it precedes any container work.

---

## 5. Pod spec subset (`tool/pod` contract)

YAML, matching the Artemis pod-spec format (confirmed: Artemis pod files are YAML with a
`$schema` line, `name`, `sdk-version`, and a `containers` map). Reuse Artemis field **names**
where they exist; add the one field nodus needs.

```yaml
name: vin-stack                       # optional, informational
sdk-version: v2.0.0-alpha.192         # optional; if present must equal host SDK_VERSION (guard)
containers:
  vin:
    entrypoint: examples/vindriktning/vindriktning.toit   # required; relative to the pod file's dir
    lifecycle: run-loop               # nodus extension (Artemis has none): run-once | run-loop
    triggers: [boot]                  # nodus flag-grammar strings: boot, gpio-high=21, interval=30, …
    runlevel: 3                       # optional, default 3
```

Per container this maps exactly onto the existing `deployOpts{Name, Lifecycle, Triggers,
Runlevel}` and `apiclient.InstallOpts`.

**Deliberate divergences from the full Artemis schema (v1, documented):**
- `triggers` uses **nodus's flag-string grammar** (1:1 with `validateDeployOpts` +
  `InstallOpts.Triggers`), *not* Artemis's structured trigger objects (`- interval: 5s`).
  Avoids a translation layer; structured triggers can be adopted later.
- `lifecycle` is a **nodus extension** — run-once/run-loop is a supervisor concept Artemis
  lacks.
- **Rejected with a structured error** (not silently ignored) in v1: `connections`,
  `firmware-envelope`, `partitions`, `max-offline` (these are flash-time inputs, not runtime
  deploy), and `snapshot`/`git`/`branch` containers, `background`/`critical`/`defines`/
  `arguments`/`extends`. Rejecting unknown/unsupported keys matters for the small LLM on
  Machine B — silent ignores read as success.

---

## 6. `telemetry_tail` tool contract

A thin wrapper over the telemetry read the tool already has (`apiclient.QueryTelemetryAfter`
— the engine behind `nodus monitor`). This is the read half the issue says nodus MCP keeps
(vs proxying porta's reads).

**Input:**
```json
{ "node": "vin", "kind": "log", "after_us": 0, "limit": 100 }
```
- `kind` — optional filter (`log` / `metric` / `panic` / `reset`).
- `after_us` — cursor for incremental polling (0 = from the start of retained data).
- `limit` — max rows.

**Output:**
```json
{ "rows": [ { "ts_us": 173…, "kind": "log", "…": "…" } ], "next_after_us": 173… }
```
`next_after_us` lets the agent poll forward without duplicates. **Non-streaming**: MCP tool
calls are request/response; the agent loops on the cursor. (Live SSE streaming is a possible
v2 refinement, not v1.)

---

## 7. Transport & auth

- **Streamable HTTP** via the MCP **Go SDK** (`github.com/modelcontextprotocol/go-sdk` —
  new dependency; Go, same family as jast-gw). Started by `nodus mcp [--addr] [--allow-cidr]`.
- **Bind to the tailnet interface** — default listen on the `tailscale0` / `100.x` address,
  **not** `0.0.0.0`. The tailnet (WireGuard, per-device identity) is the auth boundary.
- **Tailscale ACLs** gate which peers reach the writable port — operational config,
  documented in the README, not nodus code.
- **v1 auth = tailnet-only** (no bearer token — YAGNI/thinnest). A `--allow-cidr` guard
  mirroring porta's CIDR gating is a cheap defense-in-depth default. Bearer-token auth is a
  documented v2 option, not built now.

---

## 8. Error & gating shape

All tool failures return a **structured error object** `{ code, message, detail? }`, never a
bare string — the issue calls this out as mattering for the small local LLM. Codes surface
the existing CLI preconditions, classified by the MCP layer from the errors that
`runDeploy` / `build` / `apiclient` already return:

| code | raised when |
|------|-------------|
| `pod_invalid` | unparseable YAML / unknown or unsupported key / missing entrypoint / bad trigger grammar |
| `node_unknown_identity` | node hasn't reported chip/sdk yet (can't SDK-guard) |
| `sdk_mismatch` | build SDK ≠ node SDK and `force` false — message names both versions + the `force` escape |
| `toolchain_error` | the local Toit toolchain SDK version can't be read (broken/missing toolchain) |
| `compile_failed` | `toit compile` non-zero (detail = stderr) |
| `enqueue_failed` | porta Install/API error (detail = HTTP status/body) |
| `node_not_found` | selector matches no node |

`pod_invalid` / `node_unknown_identity` / `sdk_mismatch` / `node_not_found` are tool-level
(returned before any container work). `compile_failed` / `enqueue_failed` are per-container
(carried in the `containers[]` result), since deploy is best-effort per container.

---

## 9. Testing

- `tool/pod` — table tests: valid pod, missing entrypoint, unknown/unsupported key, bad
  trigger grammar, `sdk-version` present/absent.
- `tool/deploy` — reuse the existing `apitest` fake porta server (`cli/apitest_test.go`) +
  a fake `Executor`; assert per-container results including the one-fails-others-succeed
  path and the SDK guard (unknown identity, mismatch ± `force`).
- `tool/mcp` — tool-call round-trips against an in-process server: assert structured output
  shape and every error code. Reuse the fake apiclient/exec.
- `cli/run.go` — existing `run_test.go` must stay green through the refactor (regression
  guard that Approach A preserved external behavior).
- **HW smoke** (acceptance, matching the #7–#12 pattern): author a real pod
  (`vin.pod.yaml`), `pod_deploy` it to fwkb/vin over the tailnet, confirm the new container
  via `telemetry_tail`.

---

## 10. Open / deferred (explicitly not v1)

- v2 verb surface (reboot, container_uninstall, the `set_*` family, name/set, flash, panic,
  `run` single-container shorthand).
- Declarative whole-node convergence (replace-not-merge pod semantics).
- Synchronous deploy convergence confirmation (block+poll until the node report shows the
  new image id).
- Live SSE telemetry streaming.
- Bearer-token auth.
- ESPnow link impl; OTA supervisor update (A/B + rollback); firmware/image diffing.
- Structured Artemis triggers in the pod schema.
