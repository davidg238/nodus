// Copyright (c) 2026 Ekorau LLC

// tool/cli/decode.go
package cli

import (
	"bytes"
	"encoding/base64"
	"fmt"
	"io"
	"strings"
	"time"

	"github.com/davidg238/nodus/tool/build"
	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/davidg238/porta/devsdk/exec"
)

// panicDecoder symbolicates a base64 trace blob into a readable stack trace.
// The seam keeps runMonitor and the panic commands unit-testable with a fake.
type panicDecoder interface {
	Decode(blob string) (string, error)
}

// jagDecoder shells out to `jag decode <blob>`, which resolves the blob's
// embedded program UUID against jag's local snapshot cache (populated by
// `porta run`, see toolchain.RetainSnapshot). It uses exec.Runner directly (not
// the narrating exec.Executor) so decode adds no "→ jag decode …" noise to monitor output.
type jagDecoder struct{ r exec.Runner }

// newJagDecoder builds the production decoder over os/exec.
func newJagDecoder() jagDecoder { return jagDecoder{r: exec.ExecRunner{}} }

func (d jagDecoder) Decode(blob string) (string, error) {
	out, err := d.r.Run("jag", "decode", blob)
	if err != nil {
		if msg := strings.TrimSpace(string(out)); msg != "" {
			return "", fmt.Errorf("jag decode: %w: %s", err, msg)
		}
		return "", fmt.Errorf("jag decode: %w", err)
	}
	return strings.TrimSpace(string(out)), nil
}

// panicTime formats a panic row's epoch-seconds timestamp for display.
func panicTime(ts int64) string {
	return time.Unix(ts, 0).Format("2006-01-02 15:04:05")
}

// indentLines prefixes every line of s with prefix.
func indentLines(s, prefix string) string {
	lines := strings.Split(s, "\n")
	for i, l := range lines {
		lines[i] = prefix + l
	}
	return strings.Join(lines, "\n")
}

// programUUID extracts the running image's program id from a Toit panic trace
// blob. The blob is base64-encoded ubjson; the program id rides as a strongly
// typed uint8 array of 16 bytes — the marker sequence "[$U#U\x10" (array,
// element-type uint8, count uint8 = 16) followed by the 16 raw bytes, formatted
// 8-4-4-4-12 to match `toit tool snapshot uuid`. Returns ("", false) when the
// blob can't be base64-decoded or the marker isn't found, so callers fall back
// to the decoder's own error instead of guessing.
func programUUID(blob string) (string, bool) {
	raw, err := base64.StdEncoding.DecodeString(strings.TrimSpace(blob))
	if err != nil {
		return "", false
	}
	marker := []byte{'[', '$', 'U', '#', 'U', 16}
	i := bytes.Index(raw, marker)
	if i < 0 || i+len(marker)+16 > len(raw) {
		return "", false
	}
	b := raw[i+len(marker) : i+len(marker)+16]
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16]), true
}

// decodeHint explains why a panic could not be symbolicated, so "why won't this
// decode" is self-evident. It distinguishes a never-retained snapshot (the
// common case for flashed/older images) from a present-but-failing decode (where
// the decoder's real error is the useful signal). decErr is nil when no decoder
// was available.
func decodeHint(blob string, decErr error) string {
	uuid, ok := programUUID(blob)
	if ok && !build.SnapshotCached(uuid) {
		return fmt.Sprintf("snapshot %s not retained locally — decode on the build host, or re-flash/redeploy via nodus to retain it", uuid)
	}
	if decErr != nil {
		if ok {
			return fmt.Sprintf("snapshot %s present but jag decode failed: %v", uuid, decErr)
		}
		return fmt.Sprintf("jag decode failed: %v", decErr)
	}
	return "no local snapshot — decode where the image was built"
}

// renderPanic writes a panic row: a "‼ PANIC <time>" header, then the decoded
// trace (indented) or — on decode failure or a nil decoder — the raw blob plus
// a hint explaining why it could not be decoded.
func renderPanic(out io.Writer, r apiclient.DataRow, dec panicDecoder) {
	fmt.Fprintf(out, "‼ PANIC  %s\n", panicTime(r.TS))
	var decErr error
	if dec != nil {
		trace, err := dec.Decode(r.Text)
		if err == nil {
			fmt.Fprintln(out, indentLines(strings.TrimRight(trace, "\n"), "  "))
			return
		}
		decErr = err
	}
	fmt.Fprintf(out, "  %s\n  jag decode %s\n", decodeHint(r.Text, decErr), r.Text)
}

// panicSummary is the one-line summary for `panic list`: the first non-empty
// decoded line, or a fallback marker when it cannot decode.
func panicSummary(r apiclient.DataRow, dec panicDecoder) string {
	if dec != nil {
		if trace, err := dec.Decode(r.Text); err == nil {
			for _, l := range strings.Split(trace, "\n") {
				if s := strings.TrimSpace(l); s != "" {
					return s
				}
			}
		}
	}
	return "(no local snapshot — decode where built)"
}
