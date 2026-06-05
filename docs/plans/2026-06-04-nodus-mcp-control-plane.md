# nodus mcp control plane (v1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a writable MCP control plane to the `nodus` dev tool exposing two tools — `pod_deploy` (compile a pod's containers with the pinned SDK and enqueue installs) and `telemetry_tail` (cursor-paged telemetry reads) — served over Streamable HTTP bound to a Tailscale tailnet.

**Architecture:** Approach A factoring. Extract the build→install core out of `cli/run.go` into a new pure-ish `tool/deploy` package returning structured per-container results. A new `tool/pod` package parses the Artemis-style pod YAML subset. A new `tool/mcp` package registers the two tools (thin adapters over `deploy` + the porta `apiclient`) and owns the transport. `cli/run.go` becomes a single-container caller of `tool/deploy`; a new `nodus mcp` subcommand starts the server.

**Tech Stack:** Go 1.26, `github.com/modelcontextprotocol/go-sdk` (new dep, v1.x), `go.yaml.in/yaml/v3` (already transitive), `github.com/davidg238/porta/devsdk/{apiclient,exec}` (existing), cobra.

**Spec:** `docs/specs/2026-06-04-nodus-mcp-control-plane-design.md`

**Conventions for every task:** run Go commands from `tool/` (the module root: `cd tool`). Tests use the standard `go test ./...`. Commit after each task with the message shown.

---

## File structure

| Path | Responsibility |
|------|----------------|
| `tool/pod/pod.go` (new) | `Pod`/`Container` types + `Parse(path)` — YAML decode (strict unknown-key rejection), validate, resolve entrypoints relative to the pod file. |
| `tool/pod/pod_test.go` (new) | Table tests for parse/validate. |
| `tool/deploy/deploy.go` (new) | `ToolError`, `ContainerSpec`, `ContainerResult`, `Result`, `Client` interface, `Deploy(...)` — SDK guard + best-effort per-container build+install+snapshot-retain. |
| `tool/deploy/deploy_test.go` (new) | Unit tests with a fake `Client` + stub `exec.Runner`. |
| `tool/cli/run.go` (modify) | `runDeploy` delegates to `deploy.Deploy`; keeps output formatting, retain-warning print, and power-mode. |
| `tool/mcp/server.go` (new) | `NewServer(api, ex) *sdk.Server`, `ListenAndServe`, handler deps (`deployer`/`reader` interfaces). |
| `tool/mcp/pod_deploy.go` (new) | `pod_deploy` input/output types + handler. |
| `tool/mcp/telemetry_tail.go` (new) | `telemetry_tail` input/output types + handler. |
| `tool/mcp/mcp_test.go` (new) | Handler unit tests + an in-memory round-trip test. |
| `tool/cli/mcp_cmd.go` (new) | `newMCPCmd()` cobra command. |
| `tool/cli/mcp_cmd_test.go` (new) | Flag-registration + tailnet-warning test. |
| `tool/cli/root.go` (modify) | Register `newMCPCmd()`. |
| `tool/README` / `docs/` (modify) | Document `nodus mcp --addr $(tailscale ip -4):PORT` + ACL. |

---

## Task 0: Add the MCP Go SDK dependency

**Files:**
- Modify: `tool/go.mod`, `tool/go.sum`

- [ ] **Step 1: Add the dependency**

Run:
```bash
cd tool && go get github.com/modelcontextprotocol/go-sdk@v1.6.1
```
Expected: `go.mod` gains `require github.com/modelcontextprotocol/go-sdk v1.6.1`.

- [ ] **Step 2: Confirm the API surface matches the plan**

Run:
```bash
cd tool && go doc github.com/modelcontextprotocol/go-sdk/mcp.AddTool && \
  go doc github.com/modelcontextprotocol/go-sdk/mcp.NewStreamableHTTPHandler
```
Expected: `AddTool` is generic `AddTool[In, Out any](s *Server, t *Tool, h ToolHandlerFor[In, Out])` and the handler shape is `func(context.Context, *CallToolRequest, In) (*CallToolResult, Out, error)`. `NewStreamableHTTPHandler(getServer func(*http.Request) *Server, opts *StreamableHTTPOptions) *StreamableHTTPHandler`. If signatures differ from this, STOP and reconcile the later tasks before continuing.

- [ ] **Step 3: Commit**

```bash
cd tool && git add go.mod go.sum && \
  git commit -m "build(tool): add modelcontextprotocol/go-sdk v1.6.1 for nodus mcp"
```

---

## Task 1: `tool/pod` — parse + validate the pod YAML subset

**Files:**
- Create: `tool/pod/pod.go`
- Test: `tool/pod/pod_test.go`

- [ ] **Step 1: Write the failing tests**

Create `tool/pod/pod_test.go`:
```go
package pod

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func writePod(t *testing.T, body string) string {
	t.Helper()
	dir := t.TempDir()
	p := filepath.Join(dir, "x.pod.yaml")
	if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestParseValid(t *testing.T) {
	path := writePod(t, `
name: vin-stack
sdk-version: v2.0.0-alpha.192
containers:
  vin:
    entrypoint: app/vin.toit
    lifecycle: run-loop
    triggers: [boot]
    runlevel: 5
  ctrl:
    entrypoint: app/ctrl.toit
    lifecycle: run-once
`)
	p, err := Parse(path)
	if err != nil {
		t.Fatalf("Parse: %v", err)
	}
	if p.Name != "vin-stack" || p.SDKVersion != "v2.0.0-alpha.192" {
		t.Fatalf("meta = %+v", p)
	}
	if len(p.Containers) != 2 || p.Containers[0].Name != "ctrl" || p.Containers[1].Name != "vin" {
		t.Fatalf("containers not sorted by name: %+v", p.Containers)
	}
	vin := p.Containers[1]
	if !strings.HasSuffix(vin.Entrypoint, "/app/vin.toit") || !filepath.IsAbs(vin.Entrypoint) {
		t.Errorf("entrypoint not resolved absolute: %q", vin.Entrypoint)
	}
	if vin.Lifecycle != "run-loop" || vin.Runlevel != 5 || len(vin.Triggers) != 1 {
		t.Errorf("vin fields = %+v", vin)
	}
	if p.Containers[0].Runlevel != 3 { // ctrl defaulted
		t.Errorf("default runlevel = %d, want 3", p.Containers[0].Runlevel)
	}
}

func TestParseRejectsUnknownKey(t *testing.T) {
	path := writePod(t, `
name: x
firmware-envelope: esp32
containers:
  a: {entrypoint: a.toit, lifecycle: run-once}
`)
	if _, err := Parse(path); err == nil {
		t.Fatal("expected rejection of flash-time key firmware-envelope")
	}
}

func TestParseRejectsSnapshotContainer(t *testing.T) {
	path := writePod(t, `
containers:
  a: {snapshot: a.snapshot}
`)
	if _, err := Parse(path); err == nil {
		t.Fatal("expected rejection of snapshot container in v1")
	}
}

func TestParseRequiresEntrypoint(t *testing.T) {
	path := writePod(t, `
containers:
  a: {lifecycle: run-once}
`)
	if _, err := Parse(path); err == nil {
		t.Fatal("expected missing-entrypoint error")
	}
}

func TestParseRequiresValidLifecycle(t *testing.T) {
	path := writePod(t, `
containers:
  a: {entrypoint: a.toit, lifecycle: forever}
`)
	if _, err := Parse(path); err == nil {
		t.Fatal("expected invalid-lifecycle error")
	}
	path2 := writePod(t, `
containers:
  a: {entrypoint: a.toit}
`)
	if _, err := Parse(path2); err == nil {
		t.Fatal("expected missing-lifecycle error")
	}
}

func TestParseRejectsBadTrigger(t *testing.T) {
	path := writePod(t, `
containers:
  a: {entrypoint: a.toit, lifecycle: run-loop, triggers: [wat]}
`)
	if _, err := Parse(path); err == nil {
		t.Fatal("expected bad-trigger error")
	}
	path2 := writePod(t, `
containers:
  a: {entrypoint: a.toit, lifecycle: run-loop, triggers: ["gpio-high=x"]}
`)
	if _, err := Parse(path2); err == nil {
		t.Fatal("expected non-numeric trigger value error")
	}
}

func TestParseAcceptsSchemaField(t *testing.T) {
	path := writePod(t, `
$schema: https://toit.io/schemas/artemis/pod-specification/v1.json
containers:
  a: {entrypoint: a.toit, lifecycle: run-once}
`)
	if _, err := Parse(path); err != nil {
		t.Fatalf("$schema should be accepted+ignored: %v", err)
	}
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd tool && go test ./pod/ 2>&1 | head`
Expected: build failure / FAIL — `Parse` undefined.

- [ ] **Step 3: Implement `tool/pod/pod.go`**

Create `tool/pod/pod.go`:
```go
// Package pod parses the nodus pod-spec subset (the Artemis pod-specification
// format, restricted to runtime-deployable fields) into a typed, validated Pod.
// Flash-time fields (connections, firmware-envelope, partitions, max-offline)
// and non-path containers (snapshot/git) are rejected, not silently ignored,
// so a malformed pod surfaces as an error to the caller (and the agent).
package pod

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"

	yaml "go.yaml.in/yaml/v3"
)

// Pod is a validated pod spec. Containers are sorted by name for determinism.
type Pod struct {
	Name       string
	SDKVersion string
	Containers []Container
}

// Container is one runtime container; Entrypoint is resolved to an absolute path.
type Container struct {
	Name       string
	Entrypoint string
	Lifecycle  string // run-once | run-loop
	Triggers   []string
	Runlevel   int
}

type rawPod struct {
	Schema     string                  `yaml:"$schema"`
	Version    int                     `yaml:"version"`
	Name       string                  `yaml:"name"`
	SDKVersion string                  `yaml:"sdk-version"`
	Containers map[string]rawContainer `yaml:"containers"`
}

type rawContainer struct {
	Entrypoint string   `yaml:"entrypoint"`
	Lifecycle  string   `yaml:"lifecycle"`
	Triggers   []string `yaml:"triggers"`
	Runlevel   int      `yaml:"runlevel"`
}

// Parse reads, strict-decodes, and validates a pod file. Entrypoints are
// resolved relative to the pod file's directory.
func Parse(path string) (Pod, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return Pod{}, fmt.Errorf("read pod %s: %w", path, err)
	}
	dec := yaml.NewDecoder(bytes.NewReader(data))
	dec.KnownFields(true) // reject unsupported / flash-time keys
	var raw rawPod
	if err := dec.Decode(&raw); err != nil {
		return Pod{}, fmt.Errorf("invalid pod %s: %w", path, err)
	}
	if len(raw.Containers) == 0 {
		return Pod{}, fmt.Errorf("invalid pod %s: no containers", path)
	}
	dir := filepath.Dir(path)
	p := Pod{Name: raw.Name, SDKVersion: raw.SDKVersion}
	for name, rc := range raw.Containers {
		if rc.Entrypoint == "" {
			return Pod{}, fmt.Errorf("container %q: entrypoint is required", name)
		}
		switch rc.Lifecycle {
		case "run-once", "run-loop":
		default:
			return Pod{}, fmt.Errorf("container %q: lifecycle must be run-once or run-loop, got %q", name, rc.Lifecycle)
		}
		if err := validateTriggers(rc.Triggers); err != nil {
			return Pod{}, fmt.Errorf("container %q: %w", name, err)
		}
		rl := rc.Runlevel
		if rl == 0 {
			rl = 3
		}
		p.Containers = append(p.Containers, Container{
			Name:       name,
			Entrypoint: filepath.Join(dir, rc.Entrypoint),
			Lifecycle:  rc.Lifecycle,
			Triggers:   rc.Triggers,
			Runlevel:   rl,
		})
	}
	sort.Slice(p.Containers, func(i, j int) bool { return p.Containers[i].Name < p.Containers[j].Name })
	return p, nil
}

// validateTriggers mirrors the cli flag grammar (boot, or <type>=<int>).
func validateTriggers(triggers []string) error {
	for _, spec := range triggers {
		eq := strings.Index(spec, "=")
		if eq < 0 {
			if spec != "boot" {
				return fmt.Errorf("unknown trigger: %s", spec)
			}
			continue
		}
		typ := spec[:eq]
		if _, err := strconv.ParseInt(spec[eq+1:], 10, 64); err != nil {
			return fmt.Errorf("invalid trigger value: %s", spec)
		}
		switch typ {
		case "interval", "install", "gpio-high", "gpio-low", "gpio-touch":
		default:
			return fmt.Errorf("unknown trigger: %s", typ)
		}
	}
	return nil
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd tool && go test ./pod/ -v 2>&1 | tail -20`
Expected: all `TestParse*` PASS.

- [ ] **Step 5: Commit**

```bash
cd tool && git add pod/ && \
  git commit -m "feat(pod): parse+validate the nodus pod-spec YAML subset"
```

---

## Task 2: `tool/deploy` — structured build+install core

**Files:**
- Create: `tool/deploy/deploy.go`
- Test: `tool/deploy/deploy_test.go`

- [ ] **Step 1: Write the failing tests**

Create `tool/deploy/deploy_test.go`:
```go
package deploy

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"testing"

	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/davidg238/porta/devsdk/exec"
)

// stubRunner fakes the toit toolchain: `version` → sdk; `uuid` → a uuid (empty
// when badUUID); compile/snapshot-to-image `-o` writes canned files.
type stubRunner struct {
	sdk     string
	badUUID bool
}

func (s stubRunner) Run(name string, args ...string) ([]byte, error) {
	for _, a := range args {
		if a == "version" {
			return []byte(s.sdk + "\n"), nil
		}
		if a == "uuid" {
			if s.badUUID {
				return []byte("\n"), nil
			}
			return []byte("deadbeef-uuid\n"), nil
		}
	}
	for i := 0; i < len(args)-1; i++ {
		if args[i] != "-o" {
			continue
		}
		if contains(args, "compile") {
			_ = os.WriteFile(args[i+1], []byte("SNAP"), 0o600)
		}
		if contains(args, "snapshot-to-image") {
			_ = os.WriteFile(args[i+1], []byte("IMG"), 0o600)
		}
	}
	return nil, nil
}

func contains(args []string, want string) bool {
	for _, a := range args {
		if a == want {
			return true
		}
	}
	return false
}

// fakeClient implements deploy.Client and records installs.
type fakeClient struct {
	nodeSDK    string
	identErr   error
	installErr error
	installs   []string
}

func (f *fakeClient) NodeIdentity(sel string) (string, string, error) {
	return "esp32", f.nodeSDK, f.identErr
}

func (f *fakeClient) Install(sel, name string, image io.Reader, opts apiclient.InstallOpts) (int64, string, int64, error) {
	if f.installErr != nil {
		return 0, "", 0, f.installErr
	}
	b, _ := io.ReadAll(image)
	f.installs = append(f.installs, name)
	return 42, "aabbccddeeff", int64(len(b)), nil
}

func newEx(t *testing.T, r stubRunner) *exec.Executor {
	return exec.NewExecutor(r, &bytes.Buffer{}, false)
}

func oneSpec() []ContainerSpec {
	return []ContainerSpec{{Name: "blink", Entrypoint: "/tmp/app.toit", Lifecycle: "run-loop", Triggers: []string{"boot"}, Runlevel: 3}}
}

func TestDeployHappyPath(t *testing.T) {
	t.Setenv("PORTA_SNAPSHOT_DIR", t.TempDir())
	c := &fakeClient{nodeSDK: "v2.0.0-alpha.192"}
	res, err := Deploy(newEx(t, stubRunner{sdk: "v2.0.0-alpha.192"}), c, "sel", "", oneSpec(), false)
	if err != nil {
		t.Fatalf("Deploy: %v", err)
	}
	if res.Node != "aabbccddeeff" || len(res.Containers) != 1 {
		t.Fatalf("result = %+v", res)
	}
	got := res.Containers[0]
	if got.Status != "enqueued" || got.CommandID != 42 || got.Size != 3 || got.Err != nil {
		t.Fatalf("container result = %+v", got)
	}
	if len(c.installs) != 1 {
		t.Fatalf("expected one install, got %d", len(c.installs))
	}
}

func TestDeployBlocksUnknownIdentityEvenWithForce(t *testing.T) {
	c := &fakeClient{nodeSDK: ""} // unknown
	_, err := Deploy(newEx(t, stubRunner{sdk: "v2.0.0-alpha.192"}), c, "sel", "", oneSpec(), true)
	te, ok := err.(*ToolError)
	if !ok || te.Code != "node_unknown_identity" {
		t.Fatalf("want node_unknown_identity, got %v", err)
	}
}

func TestDeployRefusesSDKMismatchUnlessForce(t *testing.T) {
	c := &fakeClient{nodeSDK: "v2.0.0-alpha.192"}
	ex := newEx(t, stubRunner{sdk: "v9.9.9"})
	_, err := Deploy(ex, c, "sel", "", oneSpec(), false)
	if te, ok := err.(*ToolError); !ok || te.Code != "sdk_mismatch" {
		t.Fatalf("want sdk_mismatch, got %v", err)
	}
	t.Setenv("PORTA_SNAPSHOT_DIR", t.TempDir())
	if _, err := Deploy(ex, c, "sel", "", oneSpec(), true); err != nil {
		t.Fatalf("force should override: %v", err)
	}
}

func TestDeployPodSDKMismatch(t *testing.T) {
	c := &fakeClient{nodeSDK: "v2.0.0-alpha.192"}
	ex := newEx(t, stubRunner{sdk: "v2.0.0-alpha.192"})
	_, err := Deploy(ex, c, "sel", "v1.2.3", oneSpec(), false) // pod declares a different sdk
	if te, ok := err.(*ToolError); !ok || te.Code != "sdk_mismatch" {
		t.Fatalf("want sdk_mismatch for pod-declared sdk, got %v", err)
	}
}

func TestDeployBestEffortPerContainer(t *testing.T) {
	t.Setenv("PORTA_SNAPSHOT_DIR", t.TempDir())
	c := &fakeClient{nodeSDK: "v2.0.0-alpha.192", installErr: fmt.Errorf("boom")}
	specs := []ContainerSpec{
		{Name: "a", Entrypoint: "/tmp/a.toit", Lifecycle: "run-once", Runlevel: 3},
	}
	res, err := Deploy(newEx(t, stubRunner{sdk: "v2.0.0-alpha.192"}), c, "sel", "", specs, false)
	if err != nil {
		t.Fatalf("guard should pass: %v", err)
	}
	if res.Containers[0].Status != "failed" || res.Containers[0].Err.Code != "enqueue_failed" {
		t.Fatalf("expected enqueue_failed, got %+v", res.Containers[0])
	}
}

func TestDeployRetainWarningOnBadUUID(t *testing.T) {
	t.Setenv("PORTA_SNAPSHOT_DIR", t.TempDir())
	c := &fakeClient{nodeSDK: "v2.0.0-alpha.192"}
	res, err := Deploy(newEx(t, stubRunner{sdk: "v2.0.0-alpha.192", badUUID: true}), c, "sel", "", oneSpec(), false)
	if err != nil {
		t.Fatalf("Deploy: %v", err)
	}
	if res.Containers[0].Status != "enqueued" || res.Containers[0].RetainWarning == "" {
		t.Fatalf("expected enqueued + retain warning, got %+v", res.Containers[0])
	}
}
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `cd tool && go test ./deploy/ 2>&1 | head`
Expected: build failure — `Deploy`, `ToolError`, `ContainerSpec` undefined.

- [ ] **Step 3: Implement `tool/deploy/deploy.go`**

Create `tool/deploy/deploy.go`:
```go
// Package deploy is the shared compile→install core behind both `nodus run`
// (single container) and the MCP pod_deploy tool (N containers). It runs the
// SDK guard once, then deploys each container best-effort, returning structured
// per-container results. It does not print.
package deploy

import (
	"bytes"
	"io"

	"github.com/davidg238/nodus/tool/build"
	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/davidg238/porta/devsdk/exec"
)

// ToolError is a structured, agent-legible failure: a stable code plus a
// human message and optional detail (e.g. compiler stderr).
type ToolError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
	Detail  string `json:"detail,omitempty"`
}

func (e *ToolError) Error() string { return e.Message }

// ContainerSpec is one unit to deploy. Entrypoint is an absolute path.
type ContainerSpec struct {
	Name       string
	Entrypoint string
	Lifecycle  string
	Triggers   []string
	Runlevel   int
}

// ContainerResult is the per-container outcome. Status is "enqueued" | "failed".
type ContainerResult struct {
	Name          string     `json:"name"`
	Status        string     `json:"status"`
	CommandID     int64      `json:"command_id,omitempty"`
	Size          int64      `json:"size,omitempty"`
	RetainWarning string     `json:"retain_warning,omitempty"`
	Err           *ToolError `json:"error,omitempty"`
}

// Result is the whole deploy outcome.
type Result struct {
	Node       string            `json:"node"`
	Containers []ContainerResult `json:"containers"`
}

// Client is the porta control-plane surface Deploy needs; *apiclient.Client
// satisfies it.
type Client interface {
	NodeIdentity(sel string) (chip, sdk string, err error)
	Install(sel, name string, image io.Reader, opts apiclient.InstallOpts) (int64, string, int64, error)
}

// Deploy runs the SDK guard once, then deploys each spec best-effort. A guard
// failure returns (Result{}, *ToolError). Otherwise every spec yields a
// ContainerResult (some may carry Err); the returned error is nil.
//
// declaredSDK is the pod's optional sdk-version; when set it must equal the
// active toolchain SDK (unless force). force also skips the node-vs-toolchain
// SDK match (but never the unknown-identity block).
func Deploy(ex *exec.Executor, c Client, sel, declaredSDK string, specs []ContainerSpec, force bool) (Result, error) {
	_, nodeSDK, err := c.NodeIdentity(sel)
	if err != nil {
		return Result{}, &ToolError{Code: "node_not_found", Message: "node lookup failed for " + sel, Detail: err.Error()}
	}
	if nodeSDK == "" {
		return Result{}, &ToolError{Code: "node_unknown_identity", Message: "node " + sel + " hasn't reported its firmware identity yet — wait for a check-in (or flash it) before deploying"}
	}
	active, err := build.SDKVersion(ex)
	if err != nil {
		return Result{}, &ToolError{Code: "compile_failed", Message: "could not read the local toolchain SDK version", Detail: err.Error()}
	}
	if declaredSDK != "" && declaredSDK != active && !force {
		return Result{}, &ToolError{Code: "sdk_mismatch", Message: "pod declares sdk-version " + declaredSDK + " but the local toolchain is " + active + " (use force to override)"}
	}
	if !force {
		if err := build.CheckSDK(nodeSDK, active); err != nil {
			return Result{}, &ToolError{Code: "sdk_mismatch", Message: err.Error()}
		}
	}

	res := Result{Node: sel, Containers: make([]ContainerResult, 0, len(specs))}
	for _, s := range specs {
		img, snap, cleanup, err := build.Build(ex, s.Entrypoint)
		if err != nil {
			res.Containers = append(res.Containers, ContainerResult{Name: s.Name, Status: "failed",
				Err: &ToolError{Code: "compile_failed", Message: "failed to build " + s.Name, Detail: err.Error()}})
			continue
		}
		cmdID, nodeID, size, err := c.Install(sel, s.Name, bytes.NewReader(img), apiclient.InstallOpts{
			Lifecycle: s.Lifecycle, Runlevel: s.Runlevel, Triggers: s.Triggers,
		})
		cr := ContainerResult{Name: s.Name}
		if err != nil {
			cr.Status = "failed"
			cr.Err = &ToolError{Code: "enqueue_failed", Message: "failed to enqueue " + s.Name, Detail: err.Error()}
		} else {
			cr.Status = "enqueued"
			cr.CommandID = cmdID
			cr.Size = size
			if nodeID != "" {
				res.Node = nodeID
			}
			if _, rerr := build.RetainSnapshot(ex, snap); rerr != nil {
				cr.RetainWarning = "snapshot not retained for panic decode: " + rerr.Error()
			}
		}
		cleanup()
		res.Containers = append(res.Containers, cr)
	}
	return res, nil
}
```

- [ ] **Step 4: Run the tests to verify they pass**

Run: `cd tool && go test ./deploy/ -v 2>&1 | tail -20`
Expected: all `TestDeploy*` PASS.

- [ ] **Step 5: Commit**

```bash
cd tool && git add deploy/ && \
  git commit -m "feat(deploy): structured build+install core (SDK guard, best-effort per container)"
```

---

## Task 3: Refactor `cli/run.go` onto `tool/deploy`

**Files:**
- Modify: `tool/cli/run.go:33-71` (the `runDeploy` function body)
- Test: `tool/cli/run_test.go` (unchanged — it is the regression guard)

- [ ] **Step 1: Run the existing tests to confirm the baseline is green**

Run: `cd tool && go test ./cli/ -run TestRunDeploy 2>&1 | tail -5`
Expected: PASS (before any change).

- [ ] **Step 2: Replace the body of `runDeploy`**

In `tool/cli/run.go`, replace the entire `runDeploy` function (lines 33-71) with:
```go
func runDeploy(out io.Writer, c *apiclient.Client, ex *exec.Executor, sel, appPath string, opts deployOpts, force bool) error {
	spec := deploy.ContainerSpec{
		Name: opts.Name, Entrypoint: appPath, Lifecycle: opts.Lifecycle,
		Triggers: opts.Triggers, Runlevel: opts.Runlevel,
	}
	res, err := deploy.Deploy(ex, c, sel, "", []deploy.ContainerSpec{spec}, force)
	if err != nil {
		return err // guard failure (unknown identity / sdk mismatch / node not found)
	}
	cr := res.Containers[0]
	if cr.Err != nil {
		return cr.Err // build/enqueue failure → propagate as the run error
	}
	fmt.Fprintf(out, "%s: built %s (%d B), enqueued run (command #%d)\n", res.Node, cr.Name, cr.Size, cr.CommandID)
	if cr.RetainWarning != "" {
		fmt.Fprintf(out, "warning: %s\n", cr.RetainWarning)
	}
	if opts.PowerMode != "" {
		if _, _, err := c.Command(sel, "set-power-mode", map[string]any{"mode": opts.PowerMode}); err != nil {
			return err
		}
	}
	return nil
}
```

- [ ] **Step 3: Fix imports**

In `tool/cli/run.go`, the import block: add `"github.com/davidg238/nodus/tool/deploy"`, and remove `"bytes"` and `"github.com/davidg238/nodus/tool/build"` **only if** they are no longer referenced elsewhere in the file. Verify:
```bash
cd tool && grep -nE 'bytes\.|build\.' cli/run.go
```
If `build.` still appears (e.g. `build.SDKVersion` in `newRunCmd`), keep the build import. Remove `bytes` if no `bytes.` remains. Then:
```bash
cd tool && goimports -w cli/run.go 2>/dev/null || gofmt -w cli/run.go
```

- [ ] **Step 4: Run the tests to verify they still pass**

Run: `cd tool && go test ./cli/ -run TestRunDeploy -v 2>&1 | tail -20`
Expected: all six `TestRunDeploy*` PASS unchanged (happy path, unknown identity, sdk mismatch, power mode, retain, retain-failure-nonfatal).

- [ ] **Step 5: Run the whole tool suite**

Run: `cd tool && go test ./... 2>&1 | tail -20`
Expected: all packages PASS.

- [ ] **Step 6: Commit**

```bash
cd tool && git add cli/run.go && \
  git commit -m "refactor(cli): runDeploy delegates to tool/deploy (Approach A)"
```

---

## Task 4: `tool/mcp` — `pod_deploy` tool

**Files:**
- Create: `tool/mcp/server.go` (deps + interfaces only, this task)
- Create: `tool/mcp/pod_deploy.go`
- Test: `tool/mcp/mcp_test.go` (pod_deploy portion)

- [ ] **Step 1: Write the failing test**

Create `tool/mcp/mcp_test.go`:
```go
package mcp

import (
	"bytes"
	"context"
	"io"
	"os"
	"path/filepath"
	"testing"

	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/davidg238/porta/devsdk/exec"
	sdk "github.com/modelcontextprotocol/go-sdk/mcp"
)

type stubRunner struct{ sdk string }

func (s stubRunner) Run(name string, args ...string) ([]byte, error) {
	for _, a := range args {
		if a == "version" {
			return []byte(s.sdk + "\n"), nil
		}
		if a == "uuid" {
			return []byte("deadbeef-uuid\n"), nil
		}
	}
	for i := 0; i < len(args)-1; i++ {
		if args[i] == "-o" {
			_ = os.WriteFile(args[i+1], []byte("IMG"), 0o600)
		}
	}
	return nil, nil
}

type fakeDeployer struct{ nodeSDK string }

func (f fakeDeployer) NodeIdentity(string) (string, string, error) { return "esp32", f.nodeSDK, nil }
func (f fakeDeployer) Install(sel, name string, image io.Reader, opts apiclient.InstallOpts) (int64, string, int64, error) {
	b, _ := io.ReadAll(image)
	return 7, "aabbccddeeff", int64(len(b)), nil
}

type fakeReader struct{ rows []apiclient.DataRow }

func (f fakeReader) QueryTelemetryAfter(sel string, after int64, kind string, limit int) ([]apiclient.DataRow, error) {
	return f.rows, nil
}

func newHandlers(t *testing.T, nodeSDK string, rows []apiclient.DataRow) *handlers {
	t.Setenv("PORTA_SNAPSHOT_DIR", t.TempDir())
	return &handlers{
		dep: fakeDeployer{nodeSDK: nodeSDK},
		rd:  fakeReader{rows: rows},
		ex:  exec.NewExecutor(stubRunner{sdk: "v2.0.0-alpha.192"}, &bytes.Buffer{}, false),
	}
}

func writePod(t *testing.T, body string) string {
	t.Helper()
	dir := t.TempDir()
	// write the entrypoint the pod references so build resolves a real path
	_ = os.WriteFile(filepath.Join(dir, "a.toit"), []byte("main:\n  return\n"), 0o600)
	p := filepath.Join(dir, "x.pod.yaml")
	if err := os.WriteFile(p, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestPodDeployEnqueues(t *testing.T) {
	h := newHandlers(t, "v2.0.0-alpha.192", nil)
	path := writePod(t, `
containers:
  a: {entrypoint: a.toit, lifecycle: run-once, triggers: [boot]}
`)
	_, out, err := h.podDeploy(context.Background(), &sdk.CallToolRequest{},
		podDeployInput{PodPath: path, Node: "sel"})
	if err != nil {
		t.Fatalf("podDeploy: %v", err)
	}
	if out.Error != nil || len(out.Containers) != 1 || out.Containers[0].Status != "enqueued" {
		t.Fatalf("out = %+v", out)
	}
	if out.Containers[0].CommandID != 7 {
		t.Errorf("command id = %d", out.Containers[0].CommandID)
	}
}

func TestPodDeployInvalidPodIsStructuredError(t *testing.T) {
	h := newHandlers(t, "v2.0.0-alpha.192", nil)
	path := writePod(t, `
containers:
  a: {entrypoint: a.toit}
`) // missing lifecycle
	res, out, err := h.podDeploy(context.Background(), &sdk.CallToolRequest{},
		podDeployInput{PodPath: path, Node: "sel"})
	if err != nil {
		t.Fatalf("expected a structured error in the result, not a Go error: %v", err)
	}
	if res == nil || !res.IsError || out.Error == nil || out.Error.Code != "pod_invalid" {
		t.Fatalf("want pod_invalid structured error, res=%v out=%+v", res, out)
	}
}

func TestPodDeploySDKGuardIsStructuredError(t *testing.T) {
	h := newHandlers(t, "", nil) // node identity unknown
	path := writePod(t, `
containers:
  a: {entrypoint: a.toit, lifecycle: run-once}
`)
	res, out, err := h.podDeploy(context.Background(), &sdk.CallToolRequest{},
		podDeployInput{PodPath: path, Node: "sel"})
	if err != nil {
		t.Fatalf("unexpected Go error: %v", err)
	}
	if !res.IsError || out.Error == nil || out.Error.Code != "node_unknown_identity" {
		t.Fatalf("want node_unknown_identity, out=%+v", out)
	}
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `cd tool && go test ./mcp/ 2>&1 | head`
Expected: build failure — `handlers`, `podDeployInput`, `podDeployOutput` undefined.

- [ ] **Step 3: Implement `tool/mcp/server.go` (deps + interfaces)**

Create `tool/mcp/server.go`:
```go
// Package mcp serves the nodus writable control plane over Streamable HTTP:
// pod_deploy (compile + enqueue a pod's containers) and telemetry_tail
// (cursor-paged reads). It is a thin adapter over tool/deploy and the porta
// apiclient; the SDK is imported as `sdk` to avoid colliding with this package.
package mcp

import (
	"io"

	"github.com/davidg238/nodus/tool/deploy"
	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/davidg238/porta/devsdk/exec"
)

// deployer is the porta surface pod_deploy needs (satisfied by *apiclient.Client
// and by deploy.Client — identical method set).
type deployer interface {
	NodeIdentity(sel string) (chip, sdk string, err error)
	Install(sel, name string, image io.Reader, opts apiclient.InstallOpts) (int64, string, int64, error)
}

// reader is the porta surface telemetry_tail needs.
type reader interface {
	QueryTelemetryAfter(sel string, after int64, kind string, limit int) ([]apiclient.DataRow, error)
}

// handlers carries the dependencies the tool handlers close over.
type handlers struct {
	dep deployer
	rd  reader
	ex  *exec.Executor
}

// ensure deploy.Client is satisfiable by deployer (compile-time doc).
var _ deploy.Client = (deployer)(nil)
```

- [ ] **Step 4: Implement `tool/mcp/pod_deploy.go`**

Create `tool/mcp/pod_deploy.go`:
```go
package mcp

import (
	"context"

	"github.com/davidg238/nodus/tool/deploy"
	"github.com/davidg238/nodus/tool/pod"
	sdk "github.com/modelcontextprotocol/go-sdk/mcp"
)

type podDeployInput struct {
	PodPath string `json:"pod_path" jsonschema:"path on Machine A's working tree to the pod YAML"`
	Node    string `json:"node" jsonschema:"porta node selector (id or name)"`
	Force   bool   `json:"force,omitempty" jsonschema:"deploy even if the build SDK differs from the node's"`
}

type podDeployOutput struct {
	Node       string                   `json:"node,omitempty"`
	Containers []deploy.ContainerResult `json:"containers,omitempty"`
	Error      *deploy.ToolError        `json:"error,omitempty"`
}

func (h *handlers) podDeploy(ctx context.Context, _ *sdk.CallToolRequest, in podDeployInput) (*sdk.CallToolResult, podDeployOutput, error) {
	p, err := pod.Parse(in.PodPath)
	if err != nil {
		te := &deploy.ToolError{Code: "pod_invalid", Message: err.Error()}
		return &sdk.CallToolResult{IsError: true}, podDeployOutput{Error: te}, nil
	}
	specs := make([]deploy.ContainerSpec, len(p.Containers))
	for i, c := range p.Containers {
		specs[i] = deploy.ContainerSpec{Name: c.Name, Entrypoint: c.Entrypoint, Lifecycle: c.Lifecycle, Triggers: c.Triggers, Runlevel: c.Runlevel}
	}
	res, err := deploy.Deploy(h.ex, h.dep, in.Node, p.SDKVersion, specs, in.Force)
	if err != nil {
		te, ok := err.(*deploy.ToolError)
		if !ok {
			te = &deploy.ToolError{Code: "enqueue_failed", Message: err.Error()}
		}
		return &sdk.CallToolResult{IsError: true}, podDeployOutput{Error: te}, nil
	}
	return nil, podDeployOutput{Node: res.Node, Containers: res.Containers}, nil
}
```

- [ ] **Step 5: Run the test to verify it passes**

Run: `cd tool && go test ./mcp/ -run TestPodDeploy -v 2>&1 | tail -20`
Expected: `TestPodDeployEnqueues`, `TestPodDeployInvalidPodIsStructuredError`, `TestPodDeploySDKGuardIsStructuredError` PASS.

- [ ] **Step 6: Commit**

```bash
cd tool && git add mcp/ && \
  git commit -m "feat(mcp): pod_deploy tool with structured errors"
```

---

## Task 5: `tool/mcp` — `telemetry_tail` tool

**Files:**
- Create: `tool/mcp/telemetry_tail.go`
- Test: `tool/mcp/mcp_test.go` (append telemetry cases)

- [ ] **Step 1: Append the failing test**

Append to `tool/mcp/mcp_test.go`:
```go
func TestTelemetryTail(t *testing.T) {
	rows := []apiclient.DataRow{
		{TS: 100, Kind: "log", Text: "hello"},
		{TS: 250, Kind: "metric", Name: "pm25", Value: 14.0, ValueType: "float"},
	}
	h := newHandlers(t, "v2.0.0-alpha.192", rows)
	_, out, err := h.telemetryTail(context.Background(), &sdk.CallToolRequest{},
		telemetryTailInput{Node: "sel", Limit: 100})
	if err != nil {
		t.Fatalf("telemetryTail: %v", err)
	}
	if len(out.Rows) != 2 || out.Rows[0].TSUs != 100 || out.Rows[1].Name != "pm25" {
		t.Fatalf("rows = %+v", out.Rows)
	}
	if out.NextAfterUs != 250 {
		t.Errorf("next_after_us = %d, want 250", out.NextAfterUs)
	}
}

func TestTelemetryTailEmptyKeepsCursor(t *testing.T) {
	h := newHandlers(t, "v2.0.0-alpha.192", nil)
	_, out, err := h.telemetryTail(context.Background(), &sdk.CallToolRequest{},
		telemetryTailInput{Node: "sel", AfterUs: 999, Limit: 50})
	if err != nil {
		t.Fatalf("telemetryTail: %v", err)
	}
	if len(out.Rows) != 0 || out.NextAfterUs != 999 {
		t.Fatalf("empty tail should echo the cursor, got %+v", out)
	}
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `cd tool && go test ./mcp/ -run TestTelemetry 2>&1 | head`
Expected: build failure — `telemetryTailInput` / `telemetryTail` undefined.

- [ ] **Step 3: Implement `tool/mcp/telemetry_tail.go`**

Create `tool/mcp/telemetry_tail.go`:
```go
package mcp

import (
	"context"

	"github.com/davidg238/porta/devsdk/apiclient"
	sdk "github.com/modelcontextprotocol/go-sdk/mcp"
)

type telemetryTailInput struct {
	Node    string `json:"node" jsonschema:"porta node selector (id or name)"`
	Kind    string `json:"kind,omitempty" jsonschema:"optional filter: log, metric, panic, reset"`
	AfterUs int64  `json:"after_us,omitempty" jsonschema:"cursor: return rows with ts_us greater than this (0 = from start)"`
	Limit   int    `json:"limit,omitempty" jsonschema:"max rows (default 100)"`
}

type telemetryRow struct {
	TSUs      int64  `json:"ts_us"`
	Kind      string `json:"kind"`
	Name      string `json:"name,omitempty"`
	Value     any    `json:"value,omitempty"`
	Text      string `json:"text,omitempty"`
	ValueType string `json:"value_type,omitempty"`
}

type telemetryTailOutput struct {
	Rows        []telemetryRow `json:"rows"`
	NextAfterUs int64          `json:"next_after_us"`
}

func (h *handlers) telemetryTail(ctx context.Context, _ *sdk.CallToolRequest, in telemetryTailInput) (*sdk.CallToolResult, telemetryTailOutput, error) {
	limit := in.Limit
	if limit <= 0 {
		limit = 100
	}
	rows, err := h.rd.QueryTelemetryAfter(in.Node, in.AfterUs, in.Kind, limit)
	if err != nil {
		return &sdk.CallToolResult{IsError: true},
			telemetryTailOutput{NextAfterUs: in.AfterUs}, nil
	}
	out := telemetryTailOutput{NextAfterUs: in.AfterUs, Rows: make([]telemetryRow, 0, len(rows))}
	for _, r := range rows {
		out.Rows = append(out.Rows, telemetryRow{
			TSUs: r.TS, Kind: r.Kind, Name: r.Name, Value: r.Value, Text: r.Text, ValueType: r.ValueType,
		})
		if r.TS > out.NextAfterUs {
			out.NextAfterUs = r.TS
		}
	}
	return nil, out, nil
}

// keep apiclient imported for the row mapping type reference in tests.
var _ = apiclient.DataRow{}
```

(If `var _ = apiclient.DataRow{}` triggers an "imported and not used" elsewhere or lint, drop it — it is only a guard; `apiclient` is used by the interface in `server.go`, so this file may not need the import at all. Remove the `apiclient` import from this file if unused: `cd tool && gofmt -w mcp/telemetry_tail.go` and delete the unused import.)

- [ ] **Step 4: Run the test to verify it passes**

Run: `cd tool && go test ./mcp/ -run TestTelemetry -v 2>&1 | tail -10`
Expected: `TestTelemetryTail`, `TestTelemetryTailEmptyKeepsCursor` PASS.

- [ ] **Step 5: Commit**

```bash
cd tool && git add mcp/ && \
  git commit -m "feat(mcp): telemetry_tail cursor-paged read tool"
```

---

## Task 6: `tool/mcp` — server assembly + Streamable HTTP transport

**Files:**
- Modify: `tool/mcp/server.go` (add `NewServer` + `ListenAndServe`)
- Test: `tool/mcp/mcp_test.go` (append round-trip + tailnet-check tests)

- [ ] **Step 1: Append the failing tests**

Append to `tool/mcp/mcp_test.go`:
```go
func TestNewServerRegistersTools(t *testing.T) {
	api := apiclient.New("http://localhost:0")
	ex := exec.NewExecutor(stubRunner{sdk: "v2.0.0-alpha.192"}, &bytes.Buffer{}, false)
	srv := NewServer(api, ex)

	// Round-trip over an in-memory transport: list tools.
	ctx := context.Background()
	st, ct := sdk.NewInMemoryTransports()
	ss, err := srv.Connect(ctx, st, nil)
	if err != nil {
		t.Fatalf("server connect: %v", err)
	}
	defer ss.Close()
	client := sdk.NewClient(&sdk.Implementation{Name: "test", Version: "v0"}, nil)
	cs, err := client.Connect(ctx, ct, nil)
	if err != nil {
		t.Fatalf("client connect: %v", err)
	}
	defer cs.Close()
	lt, err := cs.ListTools(ctx, nil)
	if err != nil {
		t.Fatalf("list tools: %v", err)
	}
	names := map[string]bool{}
	for _, tl := range lt.Tools {
		names[tl.Name] = true
	}
	if !names["pod_deploy"] || !names["telemetry_tail"] {
		t.Fatalf("expected both tools registered, got %v", names)
	}
}

func TestIsTailnetAddr(t *testing.T) {
	if !isTailnetAddr("100.101.102.103:7777") {
		t.Error("CGNAT 100.64/10 should be tailnet")
	}
	if isTailnetAddr("0.0.0.0:7777") || isTailnetAddr("192.168.1.5:7777") {
		t.Error("non-CGNAT should not be tailnet")
	}
}
```

(Confirm `sdk.NewInMemoryTransports`, `Server.Connect`, `Client.Connect`, `ClientSession.ListTools` exist in the pinned SDK: `cd tool && go doc github.com/modelcontextprotocol/go-sdk/mcp.NewInMemoryTransports`. If the helper names differ in v1.6.1, adjust this test to the documented in-memory/connect API — the production code in Step 2 does not depend on these test-only helpers.)

- [ ] **Step 2: Add `NewServer` + `ListenAndServe` to `tool/mcp/server.go`**

Append to `tool/mcp/server.go` (and add the imports `"fmt"`, `"net"`, `"net/http"`, and `sdk "github.com/modelcontextprotocol/go-sdk/mcp"`):
```go
// NewServer builds the MCP server with both tools registered. The same
// *apiclient.Client satisfies both deployer and reader.
func NewServer(api *apiclient.Client, ex *exec.Executor) *sdk.Server {
	h := &handlers{dep: api, rd: api, ex: ex}
	s := sdk.NewServer(&sdk.Implementation{Name: "nodus", Version: "v1"}, nil)
	sdk.AddTool(s, &sdk.Tool{
		Name:        "pod_deploy",
		Description: "Compile a pod's containers with the pinned Toit SDK and enqueue installs on a node (additive, fire-and-enqueue). Returns per-container command ids; the node converges on its own poll cadence.",
	}, h.podDeploy)
	sdk.AddTool(s, &sdk.Tool{
		Name:        "telemetry_tail",
		Description: "Read a node's telemetry rows after a cursor (ts_us). Returns rows plus next_after_us for incremental polling.",
	}, h.telemetryTail)
	return s
}

// ListenAndServe serves the MCP server over Streamable HTTP on addr. It warns
// (does not fail) when addr is not on the Tailscale CGNAT range, since the
// tailnet is the intended auth boundary for this writable surface.
func ListenAndServe(s *sdk.Server, addr string, out io.Writer) error {
	if !isTailnetAddr(addr) {
		fmt.Fprintf(out, "warning: %s is not a Tailscale tailnet address (100.64.0.0/10); the writable control plane should bind to the tailnet (e.g. --addr $(tailscale ip -4):PORT)\n", addr)
	}
	handler := sdk.NewStreamableHTTPHandler(func(*http.Request) *sdk.Server { return s }, nil)
	fmt.Fprintf(out, "nodus mcp serving on %s\n", addr)
	return http.ListenAndServe(addr, handler)
}

// isTailnetAddr reports whether host:port's host is in the Tailscale CGNAT
// range 100.64.0.0/10.
func isTailnetAddr(addr string) bool {
	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		host = addr
	}
	ip := net.ParseIP(host)
	if ip == nil {
		return false
	}
	_, cgnat, _ := net.ParseCIDR("100.64.0.0/10")
	return cgnat.Contains(ip)
}
```

Then remove the now-redundant `var _ deploy.Client = (deployer)(nil)` line only if it causes an unused-import issue; otherwise keep it. Run `cd tool && gofmt -w mcp/server.go`.

- [ ] **Step 3: Run the tests to verify they pass**

Run: `cd tool && go test ./mcp/ -v 2>&1 | tail -25`
Expected: all `mcp` tests PASS (pod_deploy, telemetry, NewServer round-trip, isTailnetAddr).

- [ ] **Step 4: Commit**

```bash
cd tool && git add mcp/ && \
  git commit -m "feat(mcp): server assembly + Streamable HTTP transport (tailnet-bound)"
```

---

## Task 7: `nodus mcp` subcommand + wiring

**Files:**
- Create: `tool/cli/mcp_cmd.go`
- Test: `tool/cli/mcp_cmd_test.go`
- Modify: `tool/cli/root.go:23-28`

- [ ] **Step 1: Write the failing test**

Create `tool/cli/mcp_cmd_test.go`:
```go
package cli

import "testing"

func TestNewMCPCmdRegistersFlags(t *testing.T) {
	cmd := newMCPCmd()
	if cmd.Use != "mcp" {
		t.Fatalf("use = %q", cmd.Use)
	}
	if cmd.Flags().Lookup("addr") == nil {
		t.Error("missing --addr flag")
	}
	if cmd.Flags().Lookup("verbose") == nil {
		t.Error("missing --verbose flag")
	}
}

func TestRootRegistersMCP(t *testing.T) {
	root := NewRootCmd()
	var found bool
	for _, c := range root.Commands() {
		if c.Name() == "mcp" {
			found = true
		}
	}
	if !found {
		t.Fatal("root is missing the mcp subcommand")
	}
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `cd tool && go test ./cli/ -run 'TestNewMCPCmd|TestRootRegistersMCP' 2>&1 | head`
Expected: build failure — `newMCPCmd` undefined.

- [ ] **Step 3: Implement `tool/cli/mcp_cmd.go`**

Create `tool/cli/mcp_cmd.go`:
```go
package cli

import (
	"github.com/davidg238/nodus/tool/mcp"
	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/davidg238/porta/devsdk/exec"
	"github.com/spf13/cobra"
)

// newMCPCmd serves the writable MCP control plane (pod_deploy + telemetry_tail)
// over Streamable HTTP. Bind --addr to the Tailscale tailnet interface; the
// tailnet (+ Tailscale ACLs) is the auth boundary for this writable surface.
func newMCPCmd() *cobra.Command {
	var (
		addr    string
		verbose bool
	)
	cmd := &cobra.Command{
		Use:   "mcp",
		Short: "Serve the writable MCP control plane over Streamable HTTP (Tailscale-gated)",
		Long: "Serves pod_deploy + telemetry_tail to an agent. Bind --addr to the tailnet, " +
			"e.g. --addr $(tailscale ip -4):7777, and gate the port with Tailscale ACLs.",
		RunE: func(cmd *cobra.Command, args []string) error {
			api := apiclient.New(serverURL())
			ex := exec.NewExecutor(newRunner(cmd.OutOrStdout(), verbose), cmd.OutOrStdout(), false)
			srv := mcp.NewServer(api, ex)
			return mcp.ListenAndServe(srv, addr, cmd.OutOrStdout())
		},
	}
	cmd.Flags().StringVar(&addr, "addr", "100.64.0.1:7777", "tailnet listen address (host:port)")
	cmd.Flags().BoolVarP(&verbose, "verbose", "v", false, "stream every underlying tool call")
	return cmd
}
```

- [ ] **Step 4: Register the command in `tool/cli/root.go`**

In `tool/cli/root.go`, change the `root.AddCommand(...)` block (lines 23-28) to add `newMCPCmd()`:
```go
	root.AddCommand(
		newRunCmd(),
		newMonitorCmd(),
		newPanicCmd(),
		newFlashCmd(),
		newMCPCmd(),
	)
```

- [ ] **Step 5: Run the tests to verify they pass**

Run: `cd tool && go test ./cli/ -run 'TestNewMCPCmd|TestRootRegistersMCP' -v 2>&1 | tail -10`
Expected: PASS.

- [ ] **Step 6: Build the binary and smoke the command surface**

Run:
```bash
cd tool && go build ./... && go run ./cmd/nodus mcp --help 2>&1 | head -20
```
Expected: clean build; `--help` shows the `mcp` usage with `--addr` and `--verbose`.

- [ ] **Step 7: Run the full suite + vet**

Run: `cd tool && go vet ./... && go test ./... 2>&1 | tail -20`
Expected: vet clean, all packages PASS.

- [ ] **Step 8: Commit**

```bash
cd tool && git add cli/mcp_cmd.go cli/mcp_cmd_test.go cli/root.go && \
  git commit -m "feat(cli): nodus mcp subcommand serving the control plane"
```

---

## Task 8: Docs + HW acceptance smoke

**Files:**
- Create: `examples/vindriktning/vin.pod.yaml` (a real pod to deploy)
- Modify: `tool/README.md` or `docs/` (operator notes)

- [ ] **Step 1: Write an example pod**

Create `examples/vindriktning/vin.pod.yaml`:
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

- [ ] **Step 2: Document the operator workflow**

Add a `## MCP control plane (nodus mcp)` section to `tool/README.md` (create the file if absent) covering:
- `nodus mcp --addr $(tailscale ip -4):7777` starts the server; `PORTA_SERVER` / `--server` selects the gateway (same as `run`/`monitor`).
- Restrict the port with Tailscale ACLs (only the agent peer may reach it).
- The two tools: `pod_deploy(pod_path, node, force?)` (additive, fire-and-enqueue → command ids) and `telemetry_tail(node, kind?, after_us?, limit?)` (cursor-paged).
- Confirm convergence via porta's read-only MCP or `telemetry_tail` (deploy does not block).

- [ ] **Step 3: Commit the docs + example**

```bash
cd /home/david/workspaceToit/nodus && \
  git add examples/vindriktning/vin.pod.yaml tool/README.md && \
  git commit -m "docs(mcp): operator notes + example vin pod spec"
```

- [ ] **Step 4: HW acceptance smoke (manual — matches the #7–#12 pattern)**

Prerequisites: a porta gateway built from current master serving apisrv, a flashed node (fwkb or vin) checked in and reporting its SDK, and the toolchain SDK matching `host/SDK_VERSION`.

Run (in one terminal):
```bash
cd tool && PORTA_SERVER=http://<gateway>:6970 go run ./cmd/nodus mcp --addr $(tailscale ip -4):7777 -v
```
From the agent (or a manual MCP client) over the tailnet, call `pod_deploy` with `{pod_path: "examples/vindriktning/vin.pod.yaml", node: "vin"}`.

Expected:
- `pod_deploy` returns `{containers:[{name:"vin", status:"enqueued", command_id:N, size:>0}]}` immediately.
- Within a poll cycle, `telemetry_tail {node:"vin", kind:"log"}` shows the new `vin: pm25=…` lines and `next_after_us` advances on repeat calls.
- A bad pod (e.g. missing `lifecycle`) returns `IsError` + `{error:{code:"pod_invalid", …}}`.

Record the result in the session memory / PR body. No code commit for this step unless a defect is found.

---

## Self-review notes (for the implementer)

- **Spec coverage:** §3 components → Tasks 1,2,4-7; §4 pod_deploy contract → Tasks 2,4; §5 pod subset → Task 1; §6 telemetry_tail → Task 5; §7 transport/tailnet → Tasks 6,7; §8 error codes → Tasks 2 (`compile_failed`/`enqueue_failed`/`sdk_mismatch`/`node_unknown_identity`/`node_not_found`) + 4 (`pod_invalid`); §9 testing → every task's tests + Task 8 HW smoke.
- **Type consistency:** `deploy.ToolError` / `ContainerResult` / `Result` are defined in Task 2 and reused verbatim in Task 4's `podDeployOutput`. `deployer`/`reader` interfaces (Task 4 server.go) match `apiclient.Client`'s real signatures (`NodeIdentity`/`Install`/`QueryTelemetryAfter`) captured from porta. Handler signature matches the pinned go-sdk (`func(ctx, *sdk.CallToolRequest, In) (*sdk.CallToolResult, Out, error)`).
- **Known SDK-API risk:** Tasks 0 and 6 include explicit `go doc` confirmation steps for the go-sdk surface (AddTool, NewStreamableHTTPHandler, in-memory transports). If v1.6.1 differs from the documented shapes, reconcile before proceeding — the production code only depends on `AddTool` + `NewStreamableHTTPHandler` + `NewServer`.
```
