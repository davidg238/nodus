// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"bytes"
	"io"
	"os/exec"
)

// streamingRunner satisfies devsdk/exec.Runner and adds live "-v" output: when
// verbose, child stdout+stderr are teed to w AS THEY ARRIVE (rather than printed
// after the fact by exec.Executor). To avoid double-printing, callers construct
// the Executor with verbose=false so it only emits its apt-style ->/✓/✗ narration
// and never re-echoes the body — this runner owns all body output.
//
// Return-value contract (keeps the non-streamed paths correct):
//   - success: return the captured combined output (callers parse it, e.g. `toit version`).
//   - verbose + failure: return nil — the output already went to w live, so returning
//     nil keeps exec.Executor's failure-echo (its `if !e.verbose` block) from
//     reprinting it. Callers do not read the output on error.
//   - non-verbose: no live tee; return the captured output. The Executor echoes the
//     body on failure, matching porta's ExecRunner behavior exactly.
type streamingRunner struct {
	w       io.Writer
	verbose bool
}

// newRunner builds the run command's exec.Runner (live-streaming when verbose).
func newRunner(w io.Writer, verbose bool) streamingRunner {
	return streamingRunner{w: w, verbose: verbose}
}

func (r streamingRunner) Run(name string, args ...string) ([]byte, error) {
	cmd := exec.Command(name, args...)
	var buf bytes.Buffer
	if r.verbose {
		cmd.Stdout = io.MultiWriter(&buf, r.w)
		cmd.Stderr = io.MultiWriter(&buf, r.w)
	} else {
		cmd.Stdout = &buf
		cmd.Stderr = &buf
	}
	err := cmd.Run()
	if err != nil && r.verbose {
		return nil, err // already streamed live; suppress the Executor's failure re-echo
	}
	return buf.Bytes(), err
}
