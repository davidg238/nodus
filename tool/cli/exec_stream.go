package cli

import (
	"bytes"
	"io"
	"os/exec"
)

// streamingRunner satisfies devsdk/exec.Runner. When verbose, it tees child
// stdout+stderr to w live (and still returns combined output for the caller);
// otherwise it behaves like the default combined-output runner.
type streamingRunner struct {
	w       io.Writer
	verbose bool
}

// newRunner picks the live-streaming runner when verbose, else the plain one.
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
	return buf.Bytes(), err
}
