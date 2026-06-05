# nodus dev tool

CLI for building, deploying, and observing nodus nodes from a development machine.

## MCP control plane (nodus mcp)

### What it is

A **writable MCP control plane** served by `nodus mcp` over Streamable HTTP. An agentic LLM connects to it to compile, deploy, and observe containers on LAN-reachable nodus nodes. It complements porta's read-only `/mcp` endpoint — the agent connects to both: porta for fleet state, nodus for deploy actions.

### Starting the server

```
nodus mcp --addr $(tailscale ip -4):7777
```

The gateway is selected via `$PORTA_SERVER` (e.g. `http://192.168.0.176:6970`) or `--server`, the same flag as `run`/`monitor`. The server binds Streamable HTTP on `--addr` (default `100.64.0.1:7777`). Bind to the Tailscale tailnet interface and restrict the port with Tailscale ACLs so only the intended agent peer can reach it — the tailnet is the auth boundary for this writable surface.

### Tools

#### `pod_deploy(pod_path, node, force?)`

Compiles each container in a pod YAML with the pinned SDK and enqueues the resulting images as porta `container install` commands.

- `pod_path` — absolute path on Machine A's working tree to the pod YAML.
- `node` — porta node selector (id or name).
- `force` — deploy even when the build SDK differs from the node's reported SDK (skips both the pod-declared-SDK check and the node-vs-toolchain SDK-match refusal; never skips the unknown-identity block). Default false.

Behaviour is **additive and fire-and-enqueue**: only the containers listed in the pod are touched; the tool returns per-container `command_id`s immediately without waiting for the node to apply them. The node converges on its own poll cadence via reconcile + hot-swap. Confirm convergence separately (e.g. via `telemetry_tail` or `porta monitor`).

#### `telemetry_tail(node, kind?, after_us?, limit?)`

Cursor-paged telemetry rows from porta's store.

- `node` — porta node selector.
- `kind` — optional filter: `log`, `metric`, `panic`, `reset`.
- `after_us` — cursor: return rows with `ts_us` greater than this (0 = from start).
- `limit` — max rows per call (default 100).

Returns `{ rows, next_after_us }`. Pass `next_after_us` as `after_us` on the next call to page forward.

### Pod spec format

Pod specs are a nodus-specific subset of the Artemis pod-spec YAML (same `$schema` URL; flash-time keys such as `firmware-envelope` and `connections` are rejected).

```yaml
$schema: https://toit.io/schemas/artemis/pod-specification/v1.json
name: vin
sdk-version: v2.0.0-alpha.192
containers:
  vin:
    entrypoint: vindriktning.toit
    lifecycle: run-loop
    triggers: [boot]
    runlevel: 3
```

Per-container fields:

- `entrypoint` — path to the `.toit` source file, resolved relative to the pod YAML. Required.
- `lifecycle` — `run-once` or `run-loop`. Required.
- `triggers` — list of trigger strings using the flag-string grammar: `boot`, `gpio-high=<pin>`, `interval=<seconds>`. Optional (defaults to none).
- `runlevel` — integer runlevel (default 3). Optional.

`sdk-version` at the pod level must match the local toolchain SDK unless `force` is true; `force` also skips the node-vs-toolchain SDK-match refusal (but never the unknown-identity block). Omitting `sdk-version` skips the pod-declared guard (not recommended for production deploys).

### Structured errors

All tool failures return `{ code, message, detail? }` — never a bare string — so an agent can branch on `code`:

| code | raised when |
|------|-------------|
| `pod_invalid` | unparseable YAML / unknown or unsupported key / missing entrypoint / bad trigger grammar |
| `node_unknown_identity` | node hasn't reported chip/sdk yet (can't SDK-guard) |
| `sdk_mismatch` | build SDK ≠ node SDK and `force` false — message names both versions + the `force` escape |
| `toolchain_error` | the local Toit toolchain SDK version can't be read (broken/missing toolchain) |
| `compile_failed` | `toit compile` non-zero (detail = stderr); per-container |
| `enqueue_failed` | porta Install/API error (detail = HTTP status/body); per-container |
| `node_not_found` | selector matches no node |
