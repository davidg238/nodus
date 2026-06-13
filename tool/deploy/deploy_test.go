// Copyright (c) 2026 Ekorau LLC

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

func TestDeployNodeNotFound(t *testing.T) {
	c := &fakeClient{identErr: fmt.Errorf("404 no such node")}
	_, err := Deploy(newEx(t, stubRunner{sdk: "v2.0.0-alpha.192"}), c, "ghost", "", oneSpec(), false)
	te, ok := err.(*ToolError)
	if !ok || te.Code != "node_not_found" {
		t.Fatalf("want node_not_found, got %v", err)
	}
}

// failFirstClient fails the install named "a", succeeds otherwise.
type failFirstClient struct{ installs []string }

func (f *failFirstClient) NodeIdentity(string) (string, string, error) {
	return "esp32", "v2.0.0-alpha.192", nil
}
func (f *failFirstClient) Install(sel, name string, image io.Reader, opts apiclient.InstallOpts) (int64, string, int64, error) {
	if name == "a" {
		return 0, "", 0, fmt.Errorf("boom")
	}
	io.Copy(io.Discard, image)
	f.installs = append(f.installs, name)
	return 9, "node123", 3, nil
}

func TestDeployBestEffortPerContainer(t *testing.T) {
	t.Setenv("PORTA_SNAPSHOT_DIR", t.TempDir())
	c := &failFirstClient{}
	specs := []ContainerSpec{
		{Name: "a", Entrypoint: "/tmp/a.toit", Lifecycle: "run-once", Runlevel: 3},
		{Name: "b", Entrypoint: "/tmp/b.toit", Lifecycle: "run-loop", Runlevel: 3},
	}
	res, err := Deploy(newEx(t, stubRunner{sdk: "v2.0.0-alpha.192"}), c, "sel", "", specs, false)
	if err != nil {
		t.Fatalf("guard should pass: %v", err)
	}
	if len(res.Containers) != 2 {
		t.Fatalf("expected 2 results, got %d", len(res.Containers))
	}
	if res.Containers[0].Status != "failed" || res.Containers[0].Err.Code != "enqueue_failed" {
		t.Fatalf("container a should fail enqueue, got %+v", res.Containers[0])
	}
	if res.Containers[1].Status != "enqueued" || res.Containers[1].CommandID != 9 {
		t.Fatalf("container b should still be enqueued after a failed, got %+v", res.Containers[1])
	}
	if len(c.installs) != 1 || c.installs[0] != "b" {
		t.Fatalf("only b should have installed, got %v", c.installs)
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
