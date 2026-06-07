// tool/cli/decode_url.go
package cli

import (
	"fmt"
	"net/url"
	"path/filepath"
	"strings"
)

// parseDecodeURL extracts (node, blob) from a nodus://decode?node=&blob= URL.
// net/url query parsing percent-decodes blob (base64's + / = arrive encoded).
// The scheme must be "nodus"; blob is required, node is optional.
func parseDecodeURL(raw string) (node, blob string, err error) {
	u, err := url.Parse(raw)
	if err != nil {
		return "", "", fmt.Errorf("parse decode URL: %w", err)
	}
	if u.Scheme != "nodus" {
		return "", "", fmt.Errorf("not a nodus:// URL (scheme %q)", u.Scheme)
	}
	q := u.Query()
	blob = q.Get("blob")
	if blob == "" {
		return "", "", fmt.Errorf("decode URL missing required 'blob' parameter")
	}
	return q.Get("node"), blob, nil
}

// desktopEntry builds the .desktop registering nodus as the nodus:// handler.
// exePath is baked in absolute on purpose: GNOME/browser launches do not source
// ~/.bashrc, so a bare "nodus" on Exec would often fail to resolve.
func desktopEntry(exePath string) string {
	return fmt.Sprintf(`[Desktop Entry]
Type=Application
Name=nodus decode
Exec=%s decode %%u
MimeType=x-scheme-handler/nodus;
NoDisplay=true
`, exePath)
}

type channel int

const (
	channelStdout channel = iota // running in a terminal — print plainly
	channelZenity                // GUI dialog available
	channelNotify                // no TTY, no zenity — temp file + notification
)

// chooseChannel selects how to present the trace: a terminal prints to stdout;
// a browser-launched (no-TTY) handler uses zenity if present, else notify-send.
func chooseChannel(isTTY, hasZenity bool) channel {
	if isTTY {
		return channelStdout
	}
	if hasZenity {
		return channelZenity
	}
	return channelNotify
}

// decodeTempPath builds a temp-file path for a trace, sanitizing the label
// (spaces/odd chars → '-') so it is a safe single filename.
func decodeTempPath(tmpDir, label string) string {
	safe := strings.Map(func(r rune) rune {
		switch {
		case r >= 'a' && r <= 'z', r >= 'A' && r <= 'Z', r >= '0' && r <= '9', r == '-':
			return r
		default:
			return '-'
		}
	}, label)
	return filepath.Join(tmpDir, "nodus-decode-"+safe+".txt")
}

// fallbackBody is shown when jag decode fails (no local snapshot): the raw blob
// plus the where-to-decode hint, mirroring renderPanic's fallback.
func fallbackBody(blob string) string {
	return fmt.Sprintf("(no local snapshot — decode where the image was built)\njag decode %s", blob)
}
