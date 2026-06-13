// Copyright (c) 2026 Ekorau LLC

package cli

import "testing"

func TestParseDurationSeconds(t *testing.T) {
	cases := []struct {
		in   string
		want int64
		ok   bool
	}{
		{"30", 30, true}, {"45s", 45, true}, {"5m", 300, true},
		{"2h", 7200, true}, {"1d", 86400, true}, {"", 0, false}, {"xx", 0, false},
	}
	for _, c := range cases {
		got, err := parseDurationSeconds(c.in)
		if c.ok && (err != nil || got != c.want) {
			t.Errorf("%q -> (%d,%v), want (%d,nil)", c.in, got, err, c.want)
		}
		if !c.ok && err == nil {
			t.Errorf("%q should have errored", c.in)
		}
	}
}
