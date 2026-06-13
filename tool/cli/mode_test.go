// Copyright (c) 2026 Ekorau LLC

package cli

import "testing"

func TestBuildSetModeArgs(t *testing.T) {
	// always-on: mode only.
	a, err := buildSetModeArgs("always-on", 0, 0, 0, 0)
	if err != nil {
		t.Fatal(err)
	}
	if a["mode"] != "always-on" || len(a) != 1 {
		t.Fatalf("always-on args = %+v", a)
	}
	// deep-sleep: requires max-awake + max-asleep; min-awake optional.
	d, err := buildSetModeArgs("deep-sleep", 5, 20, 300, 0)
	if err != nil {
		t.Fatal(err)
	}
	if d["mode"] != "deep-sleep" || d["min_awake_s"] != 5 || d["max_awake_s"] != 20 || d["max_asleep_s"] != 300 {
		t.Fatalf("deep-sleep args = %+v", d)
	}
	// deep-sleep with min unset (0) → 3-key map, no min_awake_s.
	dn, err := buildSetModeArgs("deep-sleep", 0, 20, 300, 0)
	if err != nil {
		t.Fatal(err)
	}
	if len(dn) != 3 {
		t.Fatalf("expected 3 keys without min, got %+v", dn)
	}
	if _, ok := dn["min_awake_s"]; ok {
		t.Fatalf("min_awake_s should be omitted when 0, got %+v", dn)
	}
	// deep-sleep missing the required caps → error.
	if _, err := buildSetModeArgs("deep-sleep", 0, 0, 0, 0); err == nil {
		t.Fatal("expected error for deep-sleep without max-awake/max-asleep")
	}
	// min > max → error (mirror the firmware validator).
	if _, err := buildSetModeArgs("deep-sleep", 30, 20, 300, 0); err == nil {
		t.Fatal("expected error for min_awake_s > max_awake_s")
	}
	// unknown mode → error.
	if _, err := buildSetModeArgs("turbo", 0, 0, 0, 0); err == nil {
		t.Fatal("expected error for unknown mode")
	}
}

func TestBuildSetModeAlwaysOnSleep(t *testing.T) {
	// sleep set → loop_sleep_s present
	a, err := buildSetModeArgs("always-on", 0, 0, 0, 300)
	if err != nil {
		t.Fatal(err)
	}
	if a["loop_sleep_s"] != 300 {
		t.Fatalf("loop_sleep_s = %v, want 300", a["loop_sleep_s"])
	}
	// sleep omitted → field absent
	a2, _ := buildSetModeArgs("always-on", 0, 0, 0, 0)
	if _, ok := a2["loop_sleep_s"]; ok {
		t.Fatal("loop_sleep_s should be omitted when --sleep unset")
	}
	// over cap → error
	if _, err := buildSetModeArgs("always-on", 0, 0, 0, maxLoopSleepS+1); err == nil {
		t.Fatal("expected cap error")
	}
	// --sleep with deep-sleep → error
	if _, err := buildSetModeArgs("deep-sleep", 0, 20, 300, 60); err == nil {
		t.Fatal("expected error: --sleep is for always-on")
	}
}

func TestConvergeArgsForExcludesLoopSleep(t *testing.T) {
	// always-on with --sleep: loop_sleep_s excluded (applies on reboot; echo is in-effect).
	a, _ := buildSetModeArgs("always-on", 0, 0, 0, 300)
	cv := convergeArgsFor(a)
	if _, ok := cv["loop_sleep_s"]; ok {
		t.Fatal("convergeArgsFor must drop loop_sleep_s (apply-on-reboot)")
	}
	if cv["mode"] != "always-on" {
		t.Fatalf("convergeArgsFor must keep mode, got %+v", cv)
	}
	// deep-sleep: every field is echoed immediately, so all are kept.
	d, _ := buildSetModeArgs("deep-sleep", 5, 20, 300, 0)
	cvd := convergeArgsFor(d)
	if len(cvd) != len(d) {
		t.Fatalf("convergeArgsFor must keep all deep-sleep fields, got %+v from %+v", cvd, d)
	}
	// source map is not mutated.
	if _, ok := a["loop_sleep_s"]; !ok {
		t.Fatal("convergeArgsFor must not mutate its input")
	}
}

func TestParseOptDurationSeconds(t *testing.T) {
	if z, err := parseOptDurationSeconds(""); err != nil || z != 0 {
		t.Fatalf("empty → %d, %v (want 0, nil)", z, err)
	}
	if s, err := parseOptDurationSeconds("5m"); err != nil || s != 300 {
		t.Fatalf("5m → %d, %v (want 300)", s, err)
	}
	if s, err := parseOptDurationSeconds("2h"); err != nil || s != 7200 {
		t.Fatalf("2h → %d, %v (want 7200)", s, err)
	}
	if s, err := parseOptDurationSeconds("20"); err != nil || s != 20 {
		t.Fatalf("bare 20 → %d, %v (want 20 seconds)", s, err)
	}
}
