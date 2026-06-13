// Copyright (c) 2026 Ekorau LLC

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

func TestParseRejectsUnsupportedVersion(t *testing.T) {
	path := writePod(t, `
version: 2
containers:
  a: {entrypoint: a.toit, lifecycle: run-once}
`)
	if _, err := Parse(path); err == nil {
		t.Fatal("expected rejection of unsupported pod-spec version 2")
	}
	path1 := writePod(t, `
version: 1
containers:
  a: {entrypoint: a.toit, lifecycle: run-once}
`)
	if _, err := Parse(path1); err != nil {
		t.Fatalf("version 1 should be accepted: %v", err)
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
