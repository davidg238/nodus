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
