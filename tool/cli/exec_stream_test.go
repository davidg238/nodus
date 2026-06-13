// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"bytes"
	"strings"
	"testing"

	"github.com/davidg238/porta/devsdk/exec"
)

// bodyLineCount counts lines whose trimmed content is exactly tok. The child's
// echoed body lands on its own line; the token may also appear inside the argv
// that exec.Executor narrates ("  sh -c echo <tok>"), so a plain strings.Count
// would conflate narration with body. Counting whole body lines isolates the
// thing under test: how many times the child's OUTPUT was printed.
func bodyLineCount(s, tok string) int {
	n := 0
	for _, ln := range strings.Split(s, "\n") {
		if strings.TrimSpace(ln) == tok {
			n++
		}
	}
	return n
}

// In verbose mode the streamingRunner tees output live; the Executor (verbose=false)
// must NOT re-echo it — the body appears exactly once.
func TestStreamingRunnerVerboseSinglePrint(t *testing.T) {
	var out bytes.Buffer
	ex := exec.NewExecutor(newRunner(&out, true), &out, false)
	if _, err := ex.Run("echo", "sh", "-c", "echo HELLO123"); err != nil {
		t.Fatal(err)
	}
	if n := bodyLineCount(out.String(), "HELLO123"); n != 1 {
		t.Fatalf("verbose output body printed %d times, want 1:\n%s", n, out.String())
	}
}

// A failing tool call in verbose mode must also print its body exactly once
// (the Executor's `if !e.verbose` failure-echo must not fire on top of the tee).
func TestStreamingRunnerVerboseFailureSinglePrint(t *testing.T) {
	var out bytes.Buffer
	ex := exec.NewExecutor(newRunner(&out, true), &out, false)
	if _, err := ex.Run("fail", "sh", "-c", "echo OOPS456; exit 1"); err == nil {
		t.Fatal("expected error")
	}
	if n := bodyLineCount(out.String(), "OOPS456"); n != 1 {
		t.Fatalf("verbose failure output body printed %d times, want 1:\n%s", n, out.String())
	}
}

// Non-verbose success returns the captured output so callers can parse it
// (e.g. build.SDKVersion parses `toit version`).
func TestStreamingRunnerReturnsOutputForParsing(t *testing.T) {
	r := newRunner(&bytes.Buffer{}, false)
	got, err := r.Run("echo", "v2.0.0-alpha.192")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(got), "v2.0.0-alpha.192") {
		t.Fatalf("expected captured output, got %q", got)
	}
}
