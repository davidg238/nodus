// Copyright (c) 2026 Ekorau LLC

package cli

import "testing"

func TestNewFlashCmdRegistersFlags(t *testing.T) {
	cmd := newFlashCmd()
	for _, f := range []string{"port", "chip", "sdk", "ssid", "psk", "gateway", "supervisor", "verbose"} {
		if cmd.Flags().Lookup(f) == nil {
			t.Errorf("missing --%s flag", f)
		}
	}
}

func TestRootMountsFlash(t *testing.T) {
	if _, _, err := NewRootCmd().Find([]string{"flash"}); err != nil {
		t.Errorf("root missing flash command: %v", err)
	}
}
