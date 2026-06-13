// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"bytes"
	"strings"
	"testing"
)

func TestMonitorCmdE2EOverAPI(t *testing.T) {
	api := newFakeAPI(t)
	api.rows = []map[string]any{
		{"id": 1, "ts": nowSec() - 30, "seq": 0, "kind": "metric", "name": "pm", "value": 42, "value_type": "int"},
	}
	root := NewRootCmd()
	var out bytes.Buffer
	root.SetOut(&out)
	root.SetArgs([]string{"--server", api.URL, "monitor", "-d", "aabbccddeeff", "--since", "1h"})
	if err := root.Execute(); err != nil {
		t.Fatalf("monitor cmd: %v", err)
	}
	if !strings.Contains(out.String(), "metric  pm=42") {
		t.Fatalf("out = %q", out.String())
	}
}

func TestRootMountsToitVerbs(t *testing.T) {
	root := NewRootCmd()
	for _, name := range []string{"run", "monitor", "panic", "mode", "rename"} {
		if _, _, err := root.Find([]string{name}); err != nil {
			t.Errorf("root missing %q command: %v", name, err)
		}
	}
}
