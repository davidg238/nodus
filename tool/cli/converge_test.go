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
