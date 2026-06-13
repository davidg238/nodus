// Copyright (c) 2026 Ekorau LLC

package mcp

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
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
	if res == nil || !res.IsError || out.Error == nil || out.Error.Code != "node_unknown_identity" {
		t.Fatalf("want node_unknown_identity, out=%+v", out)
	}
}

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

type errReader struct{}

func (errReader) QueryTelemetryAfter(string, int64, string, int) ([]apiclient.DataRow, error) {
	return nil, fmt.Errorf("boom")
}

func TestTelemetryTailErrorIsReported(t *testing.T) {
	h := newHandlers(t, "v2.0.0-alpha.192", nil)
	h.rd = errReader{}
	res, out, err := h.telemetryTail(context.Background(), &sdk.CallToolRequest{},
		telemetryTailInput{Node: "sel", AfterUs: 5})
	if err != nil {
		t.Fatalf("expected error reported in result, not as Go error: %v", err)
	}
	if res == nil || !res.IsError || len(res.Content) == 0 {
		t.Fatalf("want IsError result with content, got res=%+v", res)
	}
	if out.NextAfterUs != 5 {
		t.Errorf("cursor should be echoed on error, got %d", out.NextAfterUs)
	}
}

func TestNewServerRegistersTools(t *testing.T) {
	api := apiclient.New("http://127.0.0.1:0")
	ex := exec.NewExecutor(stubRunner{sdk: "v2.0.0-alpha.192"}, &bytes.Buffer{}, false)
	srv := NewServer(api, ex)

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
	if !isTailnetAddr("100.65.0.1") { // bare IP, no port — exercises the SplitHostPort fallback
		t.Error("bare CGNAT IP should be tailnet")
	}
}

func TestPodDeployRoundTripStructuredError(t *testing.T) {
	api := apiclient.New("http://127.0.0.1:0")
	ex := exec.NewExecutor(stubRunner{sdk: "v2.0.0-alpha.192"}, &bytes.Buffer{}, false)
	srv := NewServer(api, ex)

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

	res, err := cs.CallTool(ctx, &sdk.CallToolParams{
		Name:      "pod_deploy",
		Arguments: map[string]any{"pod_path": "/no/such/dir/x.pod.yaml", "node": "sel"},
	})
	if err != nil {
		t.Fatalf("call tool transport error: %v", err)
	}
	if !res.IsError {
		t.Fatalf("expected IsError result, got %+v", res)
	}
	// The structured error must reach the client. Marshal StructuredContent and
	// assert it carries the pod_invalid code.
	raw, _ := json.Marshal(res.StructuredContent)
	if !strings.Contains(string(raw), "pod_invalid") {
		t.Fatalf("structured content missing pod_invalid code: %s", raw)
	}
}
