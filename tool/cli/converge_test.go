// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"bytes"
	"testing"

	"github.com/davidg238/porta/devsdk/apiclient"
)

type fakeDetailer struct {
	calls   int
	flipAt  int
	want    map[string]any
	current map[string]any
}

func (f *fakeDetailer) NodeDetail(sel string) (*apiclient.NodeDetailResp, error) {
	f.calls++
	cfg := f.current
	if f.calls >= f.flipAt {
		cfg = f.want
	}
	return &apiclient.NodeDetailResp{NodeConfig: cfg}, nil
}

func TestWaitConvergeMatches(t *testing.T) {
	f := &fakeDetailer{flipAt: 3, want: map[string]any{"mode": "always-on", "poll_interval_s": float64(60)}, current: map[string]any{"mode": "deep-sleep"}}
	var out bytes.Buffer
	err := waitConverge(&out, f, "vin", map[string]any{"mode": "always-on"}, 5, 0)
	if err != nil {
		t.Fatalf("expected convergence, got %v", err)
	}
	if f.calls < 3 {
		t.Fatalf("expected to poll until flip, calls=%d", f.calls)
	}
}

func TestWaitConvergeTimesOut(t *testing.T) {
	f := &fakeDetailer{flipAt: 999, want: map[string]any{}, current: map[string]any{"mode": "deep-sleep"}}
	var out bytes.Buffer
	err := waitConverge(&out, f, "door", map[string]any{"mode": "always-on"}, 2, 0)
	if err == nil {
		t.Fatal("expected timeout error")
	}
}

func TestConfigMatchesNumericIntVsFloat(t *testing.T) {
	// want carries Go ints (from CLI flags); got is JSON-decoded float64.
	got := map[string]any{"mode": "deep-sleep", "max_asleep_s": float64(300), "max_awake_s": float64(20)}
	want := map[string]any{"mode": "deep-sleep", "max_asleep_s": 300, "max_awake_s": 20}
	if !configMatches(got, want) {
		t.Fatalf("int want should match float64 got")
	}
	// round power-of-ten cadence (≈27h) must still match (regression: "1e+05" vs "100000").
	if !configMatches(map[string]any{"max_asleep_s": float64(100000)}, map[string]any{"max_asleep_s": 100000}) {
		t.Fatalf("100000 int should match 100000 float64")
	}
	// a genuine mismatch must still fail.
	if configMatches(map[string]any{"max_asleep_s": float64(300)}, map[string]any{"max_asleep_s": 301}) {
		t.Fatalf("300 must not match 301")
	}
}
