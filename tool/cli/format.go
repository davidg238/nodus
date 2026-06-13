// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"fmt"
	"math"
	"strconv"

	"github.com/davidg238/porta/devsdk/apiclient"
)

// formatLine renders one telemetry row for `nodus monitor`, with two fixed-width
// kind columns ("log    " / "metric "). Parity with porta's telemetry.FormatLine.
func formatLine(r apiclient.DataRow) string {
	if r.Kind != "metric" {
		return fmt.Sprintf("%d  log     %s", r.TS, r.Text)
	}
	return fmt.Sprintf("%d  metric  %s=%s", r.TS, r.Name, renderMetric(r))
}

func renderMetric(r apiclient.DataRow) string {
	switch r.ValueType {
	case "string":
		return r.Text
	case "bool":
		if asInt64(r.Value) != 0 {
			return "true"
		}
		return "false"
	case "float":
		// NUMERIC affinity may have stored a whole-number float as INTEGER,
		// so r.Value can be int64 13 with ValueType "float" — coerce to
		// float64 and render with a guaranteed decimal point.
		f := asFloat64(r.Value)
		// NaN/±Inf have no JSON-legal rendering and FormatFloat would emit
		// "NaN"/"+Inf" → the ".0" patch below mangles them further; degrade.
		if math.IsNaN(f) || math.IsInf(f, 0) {
			return "null"
		}
		// strconv.FormatFloat with -1 precision drops trailing zeros, so
		// 13.0 → "13"; reinstate the ".0" tail when the rendered form has
		// no decimal point and no exponent.
		s := strconv.FormatFloat(f, 'f', -1, 64)
		if !containsAny(s, ".eE") {
			s += ".0"
		}
		return s
	case "int":
		return strconv.FormatInt(asInt64(r.Value), 10)
	default:
		return "null"
	}
}

func asInt64(v any) int64 {
	switch n := v.(type) {
	case int64:
		return n
	case float64:
		return int64(n)
	default:
		return 0
	}
}

func asFloat64(v any) float64 {
	switch n := v.(type) {
	case int64:
		return float64(n)
	case float64:
		return n
	default:
		return 0
	}
}

func containsAny(s, chars string) bool {
	for i := 0; i < len(s); i++ {
		for j := 0; j < len(chars); j++ {
			if s[i] == chars[j] {
				return true
			}
		}
	}
	return false
}
