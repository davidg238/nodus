// Copyright (c) 2026 Ekorau LLC

package cli

import "testing"

func TestRenameRequiresName(t *testing.T) {
	cmd := newRenameCmd()
	cmd.SetArgs([]string{"--device", "door"}) // no --name
	if err := cmd.Execute(); err == nil {
		t.Fatal("expected error when --name is missing")
	}
}

func TestRenameRejectsEmptyName(t *testing.T) {
	cmd := newRenameCmd()
	cmd.SetArgs([]string{"--device", "door", "--name", ""})
	if err := cmd.Execute(); err == nil {
		t.Fatal("expected error when --name is empty")
	}
}
