// tool/cli/decode_url.go
package cli

import (
	"fmt"
	"net/url"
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
