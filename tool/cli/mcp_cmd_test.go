// Copyright (c) 2026 Ekorau LLC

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
