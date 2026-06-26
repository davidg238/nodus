// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"bytes"
	"context"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/davidg238/porta/devsdk/apiclient"
)

// fakeReader is an in-memory telemetryReader (shared by monitor + panic tests).
type fakeReader struct {
	window     []apiclient.DataRow
	windowKind string
	after      [][]apiclient.DataRow
	afterCalls []int64
}

func (f *fakeReader) QueryTelemetryWindow(sel string, since, until int64, kind string, limit int) ([]apiclient.DataRow, error) {
	f.windowKind = kind
	return f.window, nil
}

func (f *fakeReader) QueryTelemetryAfter(sel string, after int64, kind string, limit int) ([]apiclient.DataRow, error) {
	f.afterCalls = append(f.afterCalls, after)
	if len(f.after) == 0 {
		return nil, nil
	}
	batch := f.after[0]
	f.after = f.after[1:]
	return batch, nil
}

func dr(id, ts int64, name string, value any, vtype string) apiclient.DataRow {
	return apiclient.DataRow{ID: id, TS: ts, Seq: id, Kind: "metric", Name: name, Value: value, ValueType: vtype}
}

// fakeDecoder: ok=true returns a canned 2-line trace; ok=false fails (no snapshot).
type fakeDecoder struct{ ok bool }

func (d fakeDecoder) Decode(blob string) (string, error) {
	if !d.ok {
		return "", errors.New("no snapshot")
	}
	return "UNHANDLED EXCEPTION: OUT_OF_BOUNDS\n  at main.foo", nil
}

func TestRunMonitorWindowPrintsAllScalars(t *testing.T) {
	f := &fakeReader{window: []apiclient.DataRow{
		dr(1, 100, "pm", int64(13), "int"),
		dr(2, 101, "t", float64(20.5), "float"),
		dr(3, 102, "door", int64(1), "bool"),
		{ID: 4, TS: 103, Kind: "metric", Name: "mode", Value: nil, Text: "auto", ValueType: "string"},
		{ID: 5, TS: 104, Kind: "log", Text: "started blink"},
	}}
	var out bytes.Buffer
	now := func() int64 { return 200 }
	if err := runMonitor(context.Background(), &out, f, nil, "dev", 200, "", false, now, 10*time.Millisecond); err != nil {
		t.Fatal(err)
	}
	want := []string{
		"100  metric  pm=13",
		"101  metric  t=20.5",
		"102  metric  door=true",
		"103  metric  mode=auto",
		"104  log     started blink",
	}
	got := strings.Split(strings.TrimRight(out.String(), "\n"), "\n")
	if len(got) != len(want) {
		t.Fatalf("got %d lines, want %d: %q", len(got), len(want), out.String())
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("line %d = %q, want %q", i, got[i], want[i])
		}
	}
}

func TestRunMonitorFollowDedupsByID(t *testing.T) {
	f := &fakeReader{
		window: []apiclient.DataRow{dr(1, 100, "pm", int64(13), "int"), dr(2, 101, "pm", int64(14), "int")},
		after:  [][]apiclient.DataRow{{dr(3, 102, "pm", int64(15), "int")}},
	}
	var out bytes.Buffer
	ctx, cancel := context.WithCancel(context.Background())
	now := func() int64 { return 200 }
	done := make(chan error, 1)
	go func() { done <- runMonitor(ctx, &out, f, nil, "dev", 200, "", true, now, 5*time.Millisecond) }()
	time.Sleep(40 * time.Millisecond)
	cancel()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("runMonitor returned %v, want nil", err)
		}
	case <-time.After(500 * time.Millisecond):
		t.Fatal("runMonitor --follow did not exit after cancel")
	}
	if n := strings.Count(out.String(), "pm=15"); n != 1 {
		t.Fatalf("pm=15 printed %d times, want 1\n%s", n, out.String())
	}
	if len(f.afterCalls) == 0 || f.afterCalls[0] != 2 {
		t.Fatalf("first after cursor = %v, want 2", f.afterCalls)
	}
}

func TestRunMonitorKindFilterPassedThrough(t *testing.T) {
	f := &fakeReader{window: []apiclient.DataRow{{ID: 1, TS: 100, Kind: "log", Text: "hi"}}}
	var out bytes.Buffer
	now := func() int64 { return 200 }
	if err := runMonitor(context.Background(), &out, f, nil, "dev", 200, "log", false, now, 10*time.Millisecond); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "hi") {
		t.Errorf("out = %q", out.String())
	}
	if f.windowKind != "log" {
		t.Errorf("window kind = %q, want log", f.windowKind)
	}
}

func TestRunMonitorDecodesPanic(t *testing.T) {
	f := &fakeReader{window: []apiclient.DataRow{{ID: 1, TS: 100, Kind: "panic", Text: "BLOB"}}}
	var out bytes.Buffer
	now := func() int64 { return 200 }
	if err := runMonitor(context.Background(), &out, f, fakeDecoder{ok: true}, "dev", 200, "", false, now, time.Millisecond); err != nil {
		t.Fatal(err)
	}
	if s := out.String(); !strings.Contains(s, "‼ PANIC") || !strings.Contains(s, "OUT_OF_BOUNDS") {
		t.Errorf("got %q", s)
	}
}

func TestRunMonitorPanicFallback(t *testing.T) {
	f := &fakeReader{window: []apiclient.DataRow{{ID: 1, TS: 100, Kind: "panic", Text: "BLOB"}}}
	var out bytes.Buffer
	now := func() int64 { return 200 }
	if err := runMonitor(context.Background(), &out, f, fakeDecoder{ok: false}, "dev", 200, "", false, now, time.Millisecond); err != nil {
		t.Fatal(err)
	}
	if s := out.String(); !strings.Contains(s, "jag decode BLOB") || !strings.Contains(s, "jag decode failed: no snapshot") {
		t.Errorf("got %q", s)
	}
}
