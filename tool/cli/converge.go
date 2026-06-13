// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"fmt"
	"io"
	"time"

	"github.com/davidg238/porta/devsdk/apiclient"
)

// detailer is the slice of the porta API client the convergence poll needs;
// an interface so tests can fake it.
type detailer interface {
	NodeDetail(sel string) (*apiclient.NodeDetailResp, error)
}

// waitConverge polls sel's persisted node_config until every key in want
// matches, or attempts is exhausted. delay is the inter-poll sleep (0 in tests).
// The node echoes its config only on boot/on-change, so a config command may
// take up to one cadence to reflect — hence the patient poll.
func waitConverge(out io.Writer, c detailer, sel string, want map[string]any, attempts int, delay time.Duration) error {
	for i := 0; i < attempts; i++ {
		d, err := c.NodeDetail(sel)
		if err == nil && configMatches(d.NodeConfig, want) {
			fmt.Fprintln(out, "converged ✓")
			return nil
		}
		if delay > 0 {
			time.Sleep(delay)
		}
	}
	return fmt.Errorf("not converged — node may be asleep; will apply on next poll")
}

// configMatches reports whether got contains every key in want with an equal
// value. want values are Go-native (ints from CLI flags, strings for mode/name);
// got values are JSON-decoded (numbers arrive as float64). Numeric keys are
// compared as float64 so int(300) matches float64(300) regardless of formatting.
func configMatches(got, want map[string]any) bool {
	if got == nil {
		return false
	}
	for k, wv := range want {
		gv, ok := got[k]
		if !ok || !valueEqual(gv, wv) {
			return false
		}
	}
	return true
}

func valueEqual(a, b any) bool {
	af, aok := toFloat(a)
	bf, bok := toFloat(b)
	if aok && bok {
		return af == bf
	}
	return fmt.Sprintf("%v", a) == fmt.Sprintf("%v", b)
}

func toFloat(v any) (float64, bool) {
	switch n := v.(type) {
	case float64:
		return n, true
	case int:
		return float64(n), true
	case int64:
		return float64(n), true
	default:
		return 0, false
	}
}
