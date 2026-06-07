# Verifying `nodus mcp` works

How to confirm the MCP control plane (`pod_deploy` + `telemetry_tail`) is working —
both the automated suite (no hardware) and the on-device smoke. Last verified
2026-06-05 against the dev/prod gateway and a real ESP32 (fwkb / `30aea41a6208`).

## 1. Automated tests (no hardware, no gateway)

Run from the Go module root:

```bash
cd tool && go test ./... && go vet ./... && go build ./...
```

The MCP feature is covered by 24 tests across three packages (plus the unchanged
`cli` regression suite). What each proves:

### `tool/pod` (8 tests) — pod-spec parsing/validation
| Test | Confirms |
|------|----------|
| `TestParseValid` | full pod → typed `Pod`; containers sorted; entrypoint resolved absolute; runlevel defaults to 3 |
| `TestParseRejectsUnknownKey` | flash-time keys (`firmware-envelope`, …) are rejected, not ignored |
| `TestParseRejectsSnapshotContainer` | non-path containers (`snapshot`/`git`) rejected in v1 |
| `TestParseRequiresEntrypoint` | missing `entrypoint` errors |
| `TestParseRequiresValidLifecycle` | `lifecycle` must be `run-once`/`run-loop` (absent or bad → error) |
| `TestParseRejectsBadTrigger` | trigger grammar enforced (`boot`, `<type>=<int>`) |
| `TestParseRejectsUnsupportedVersion` | `version: 2` rejected (only 0/absent or 1) |
| `TestParseAcceptsSchemaField` | Artemis `$schema:` accepted and ignored |

### `tool/deploy` (7 tests) — SDK guard + best-effort deploy core
| Test | Confirms |
|------|----------|
| `TestDeployHappyPath` | build → `Install` → `enqueued` result with `command_id`/`size`; `Result.Node` from the install's node id |
| `TestDeployBlocksUnknownIdentityEvenWithForce` | unknown node identity returns `node_unknown_identity` even with `force` |
| `TestDeployRefusesSDKMismatchUnlessForce` | node-vs-toolchain SDK mismatch → `sdk_mismatch`; `force` overrides |
| `TestDeployPodSDKMismatch` | pod-declared `sdk-version` ≠ toolchain → `sdk_mismatch` |
| `TestDeployNodeNotFound` | `NodeIdentity` lookup error → `node_not_found` |
| `TestDeployBestEffortPerContainer` | one container's install failure (`enqueue_failed`) does not abort the others |
| `TestDeployRetainWarningOnBadUUID` | snapshot-retention failure is non-fatal (records `RetainWarning`, stays `enqueued`) |

### `tool/mcp` (9 tests) — the tools + server + transport
| Test | Confirms |
|------|----------|
| `TestPodDeployEnqueues` | `pod_deploy` handler returns a populated `enqueued` result |
| `TestPodDeployInvalidPodIsStructuredError` | bad pod → `IsError` result + structured `{code:"pod_invalid"}`, nil Go error |
| `TestPodDeploySDKGuardIsStructuredError` | unknown identity → `IsError` + `{code:"node_unknown_identity"}` |
| `TestTelemetryTail` | rows mapped (`TS`→`ts_us`, etc.); `next_after_us` = max row ts |
| `TestTelemetryTailEmptyKeepsCursor` | empty result echoes the input cursor |
| `TestTelemetryTailErrorIsReported` | read error → `IsError` + a human-readable `Content` message |
| `TestNewServerRegistersTools` | in-memory round-trip: both `pod_deploy` + `telemetry_tail` registered (`ListTools`) |
| `TestIsTailnetAddr` | CGNAT (100.64.0.0/10) classification incl. bare-IP fallback |
| `TestPodDeployRoundTripStructuredError` | **full wire round-trip**: a `CallTool` over the in-memory transport returns `IsError` + the structured error in `StructuredContent` (an agent can branch on `code`) |

## 2. On-device smoke (real gateway + ESP32)

Prerequisites: a porta gateway reachable on the LAN serving apisrv (`:6970`); a
flashed, reporting node whose SDK matches the local toolchain (`host/SDK_VERSION`);
Tailscale up on this host.

```bash
# 1. Start the MCP server, pointing at the gateway, bound to the tailnet.
cd tool && PORTA_SERVER=http://<gateway>:6970 \
  go run ./cmd/nodus mcp --addr $(tailscale ip -4):7777
```

Call the tools from an MCP client on the tailnet (any MCP client; a ~40-line Go
client using `mcp.StreamableClientTransport{Endpoint: "http://<tailnet-ip>:7777"}`
+ `ClientSession.CallTool` works). Expected results, observed 2026-06-05 against
fwkb (`30aea41a6208`):

- **`telemetry_tail {node:"30aea41a6208"}`** → `IsError=false`, structured `rows`
  (e.g. `reset`/`panic` entries) + advancing `next_after_us`.
- **`pod_deploy {pod_path:"examples/vindriktning/vin.pod.yaml", node:"30aea41a6208"}`**
  → `IsError=false`, `{containers:[{name:"vin", status:"enqueued", command_id:N, size:42240}]}`.
  Within one poll cycle the node's serial shows:
  ```
  supervisor: applied run vin
  supervisor: fetching vin (42240 B, crc=…)
  supervisor: installed vin -> <uuid>
  supervisor: hot-started vin (<uuid>, run-loop, gid=N)   # no reboot
  ```
  and porta's node detail lists `vin` in `apps`.
- **Cleanup** (no v1 uninstall verb yet): `porta container uninstall vin -d 30aea41a6208 --server http://<gateway>:6970` → reconcile stops it → `apps` returns to its prior set.

A bad pod (e.g. missing `lifecycle`) returns `IsError=true` + `{error:{code:"pod_invalid",…}}`.
