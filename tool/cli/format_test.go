// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"testing"

	"github.com/davidg238/porta/devsdk/apiclient"
)

func TestFormatLine(t *testing.T) {
	cases := []struct {
		row  apiclient.DataRow
		want string
	}{
		{apiclient.DataRow{TS: 100, Kind: "metric", Name: "pm", Value: int64(13), ValueType: "int"}, "100  metric  pm=13"},
		{apiclient.DataRow{TS: 101, Kind: "metric", Name: "t", Value: float64(20.5), ValueType: "float"}, "101  metric  t=20.5"},
		{apiclient.DataRow{TS: 102, Kind: "metric", Name: "t", Value: float64(13), ValueType: "float"}, "102  metric  t=13.0"},
		{apiclient.DataRow{TS: 103, Kind: "metric", Name: "door", Value: int64(1), ValueType: "bool"}, "103  metric  door=true"},
		{apiclient.DataRow{TS: 104, Kind: "metric", Name: "mode", Text: "auto", ValueType: "string"}, "104  metric  mode=auto"},
		{apiclient.DataRow{TS: 105, Kind: "log", Text: "started blink"}, "105  log     started blink"},
	}
	for _, c := range cases {
		if got := formatLine(c.row); got != c.want {
			t.Errorf("formatLine(%+v) = %q, want %q", c.row, got, c.want)
		}
	}
}
