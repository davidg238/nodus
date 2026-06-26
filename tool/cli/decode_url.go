// Copyright (c) 2026 Ekorau LLC

// tool/cli/decode_url.go
package cli

import (
	"fmt"
	"io"
	"net/url"
	"os"
	osexec "os/exec"
	"path/filepath"
	"strings"

	"github.com/davidg238/porta/devsdk/exec"
	"github.com/spf13/cobra"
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

// fallbackBody is shown when jag decode fails: the raw blob plus a hint
// explaining why it could not be decoded (snapshot not retained vs. a present
// snapshot whose decode failed), mirroring renderPanic's fallback.
func fallbackBody(blob string, decErr error) string {
	return fmt.Sprintf("%s\njag decode %s", decodeHint(blob, decErr), blob)
}

// decodePresenter shows a decoded trace (or an error) to the operator. The seam
// lets runDecode be tested without a real GUI.
type decodePresenter interface {
	Present(title, body string) error
	PresentError(title, msg string) error
}

// runFn wraps a command execution (exec.Runner.Run, output discarded).
type runFn func(name string, args ...string) error

// writeFn writes a file (os.WriteFile in production).
type writeFn func(path string, data []byte) error

// osPresenter renders to whichever channel chooseChannel selects. The GUI
// channels write the body to a temp file first because the exec.Runner seam has
// no stdin.
type osPresenter struct {
	out       io.Writer
	isTTY     bool
	hasZenity bool
	tmpDir    string
	run       runFn
	writeFile writeFn
}

func (p *osPresenter) Present(title, body string) error {
	switch chooseChannel(p.isTTY, p.hasZenity) {
	case channelStdout:
		fmt.Fprintln(p.out, body)
		return nil
	case channelZenity:
		path := decodeTempPath(p.tmpDir, title)
		if err := p.writeFile(path, []byte(body)); err != nil {
			return err
		}
		return p.run("zenity", "--text-info", "--filename", path, "--title", title)
	default: // channelNotify
		path := decodeTempPath(p.tmpDir, title)
		if err := p.writeFile(path, []byte(body)); err != nil {
			return err
		}
		return p.run("notify-send", title, "trace written to "+path)
	}
}

func (p *osPresenter) PresentError(title, msg string) error {
	switch chooseChannel(p.isTTY, p.hasZenity) {
	case channelStdout:
		fmt.Fprintf(p.out, "%s: %s\n", title, msg)
		return nil
	case channelZenity:
		return p.run("zenity", "--error", "--text", msg, "--title", title)
	default:
		return p.run("notify-send", title, msg)
	}
}

// runDecode parses the URL, decodes via dec, and presents the result. A decode
// failure (no local snapshot) is presented as the raw-blob fallback, not an
// error. A bad URL is shown via PresentError. The returned error is only the
// presenter's own failure, so the caller does not double-report.
func runDecode(p decodePresenter, dec panicDecoder, rawurl string) error {
	node, blob, err := parseDecodeURL(rawurl)
	if err != nil {
		return p.PresentError("decode", err.Error())
	}
	title := "panic"
	if node != "" {
		title = "panic " + node
	}
	trace, derr := dec.Decode(blob)
	if derr != nil {
		return p.Present(title, fallbackBody(blob, derr))
	}
	return p.Present(title, trace)
}

// removeFn deletes a file (os.Remove in production).
type removeFn func(path string) error

// registerScheme writes nodus.desktop into appDir and points the nodus:// MIME
// handler at it, narrating each action to out. exePath is baked in absolute.
func registerScheme(out io.Writer, exePath, appDir string, write writeFn, run runFn) error {
	desktop := filepath.Join(appDir, "nodus.desktop")
	if err := write(desktop, []byte(desktopEntry(exePath))); err != nil {
		return fmt.Errorf("write %s: %w", desktop, err)
	}
	fmt.Fprintf(out, "wrote %s\n", desktop)
	if err := run("xdg-mime", "default", "nodus.desktop", "x-scheme-handler/nodus"); err != nil {
		return fmt.Errorf("xdg-mime default: %w", err)
	}
	fmt.Fprintln(out, "set x-scheme-handler/nodus -> nodus.desktop")
	if err := run("update-desktop-database", appDir); err != nil {
		return fmt.Errorf("update-desktop-database: %w", err)
	}
	fmt.Fprintln(out, "updated desktop database. Try clicking a [decode] link in porta now.")
	return nil
}

// unregisterScheme deletes nodus.desktop and refreshes the database. Removing the
// MIME default is best-effort (xdg-mime has no clean "unset").
func unregisterScheme(out io.Writer, appDir string, remove removeFn, run runFn) error {
	desktop := filepath.Join(appDir, "nodus.desktop")
	if err := remove(desktop); err != nil {
		return fmt.Errorf("remove %s: %w", desktop, err)
	}
	fmt.Fprintf(out, "removed %s\n", desktop)
	_ = run("update-desktop-database", appDir)
	fmt.Fprintln(out, "unregistered nodus:// handler")
	return nil
}

// execRun adapts the production os/exec runner to the runFn seam.
func execRun(name string, args ...string) error {
	_, err := exec.ExecRunner{}.Run(name, args...)
	return err
}

// osLookPath is a package var so tests can stub it; defaults to os/exec.LookPath.
var osLookPath = osexec.LookPath

// osWriteFile is the production writeFn (0644).
func osWriteFile(path string, data []byte) error { return os.WriteFile(path, data, 0o644) }

// newOSPresenter builds the production presenter from the environment: stdout
// TTY detection, zenity availability, the system temp dir, and os.WriteFile.
func newOSPresenter(out io.Writer) *osPresenter {
	isTTY := false
	if fi, err := os.Stdout.Stat(); err == nil {
		isTTY = fi.Mode()&os.ModeCharDevice != 0
	}
	_, zErr := osLookPath("zenity")
	return &osPresenter{
		out:       out,
		isTTY:     isTTY,
		hasZenity: zErr == nil,
		tmpDir:    os.TempDir(),
		run:       execRun,
		writeFile: osWriteFile,
	}
}

// applicationsDir is ~/.local/share/applications, where the .desktop is installed.
func applicationsDir() string {
	return filepath.Join(os.Getenv("HOME"), ".local", "share", "applications")
}

func newDecodeCmd() *cobra.Command {
	var register, unregister bool
	cmd := &cobra.Command{
		Use:   "decode [nodus://decode?node&blob]",
		Short: "Decode a panic from a nodus:// link (OS handler for porta's [decode] links)",
		RunE: func(cmd *cobra.Command, args []string) error {
			if register && unregister {
				return fmt.Errorf("--register and --unregister are mutually exclusive")
			}
			if register {
				exe, err := os.Executable()
				if err != nil {
					return fmt.Errorf("resolve nodus path: %w", err)
				}
				return registerScheme(cmd.OutOrStdout(), exe, applicationsDir(), osWriteFile, execRun)
			}
			if unregister {
				return unregisterScheme(cmd.OutOrStdout(), applicationsDir(), os.Remove, execRun)
			}
			if len(args) != 1 {
				return fmt.Errorf("expected a nodus://decode?... URL (or --register / --unregister)")
			}
			return runDecode(newOSPresenter(cmd.OutOrStdout()), newJagDecoder(), args[0])
		},
	}
	cmd.Flags().BoolVar(&register, "register", false, "install the nodus:// OS scheme handler (.desktop + xdg-mime)")
	cmd.Flags().BoolVar(&unregister, "unregister", false, "remove the nodus:// OS scheme handler")
	return cmd
}
