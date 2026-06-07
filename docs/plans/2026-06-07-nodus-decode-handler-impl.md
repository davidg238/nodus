# `nodus decode` URL-scheme handler — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a `nodus decode` command that handles `nodus://decode?node&blob` links from porta's web Logs panel — parse the URL, decode the panic via the existing `jagDecoder`, and display it locally (terminal or GUI) — plus self-install the OS scheme handler.

**Architecture:** A custom-scheme handler is one-way (the OS launches `nodus decode %u` detached; no channel back to the browser), so nodus draws its own display via a TTY→stdout / zenity / notify-send+tempfile fallback chain. Pure cores (URL parse, `.desktop` builder, channel selector, temp-path) are host-tested; the GUI/filesystem/`xdg-*` edges are thin and injected through seams.

**Tech Stack:** Go (cobra CLI in `tool/cli`), reuses `github.com/davidg238/porta/devsdk/exec` (`Runner`) and the existing `jagDecoder`/`panicDecoder` in `tool/cli/decode.go`. Linux/X11 only.

**Spec:** `docs/specs/2026-06-07-nodus-decode-handler-design.md`

**Reused test fakes (already in `tool/cli/decode_test.go`, same package):**
- `recordingRunner` — satisfies `exec.Runner`, records argv, returns canned out/err.
- `localDecoder{ok bool}` — a `panicDecoder`: `ok` → canned 2-line trace, else error.

---

## File Structure

- **Create** `tool/cli/decode_url.go` — the `nodus decode` command + all new logic (URL parse, channel selector, presenter, register/unregister, cobra wiring).
- **Create** `tool/cli/decode_url_test.go` — host tests for the pure cores + seam-injected edges.
- **Modify** `tool/cli/root.go` — mount `newDecodeCmd()`.
- **Modify** `docs/CLI.md` — document `nodus decode` + `--register`.

Everything lives in one focused new file because the pieces (parse → decode → present → register) are a single feature that changes together.

---

## Task 1: `parseDecodeURL` — parse the `nodus://decode` URL

**Files:**
- Create: `tool/cli/decode_url.go`
- Test: `tool/cli/decode_url_test.go`

- [ ] **Step 1: Write the failing test**

Create `tool/cli/decode_url_test.go`:

```go
package cli

import (
	"strings"
	"testing"
)

func TestParseDecodeURL(t *testing.T) {
	node, blob, err := parseDecodeURL("nodus://decode?node=30aea41a6208&blob=WyNV")
	if err != nil {
		t.Fatal(err)
	}
	if node != "30aea41a6208" {
		t.Errorf("node = %q", node)
	}
	if blob != "WyNV" {
		t.Errorf("blob = %q", blob)
	}
}

func TestParseDecodeURLPercentEncoded(t *testing.T) {
	// base64 '+ / =' arrive percent-encoded; query parsing must restore them.
	node, blob, err := parseDecodeURL("nodus://decode?node=n1&blob=ab%2Bc%2Fd%3D")
	if err != nil {
		t.Fatal(err)
	}
	if node != "n1" {
		t.Errorf("node = %q", node)
	}
	if blob != "ab+c/d=" {
		t.Errorf("blob = %q (percent-decoding failed)", blob)
	}
}

func TestParseDecodeURLWrongScheme(t *testing.T) {
	if _, _, err := parseDecodeURL("https://decode?blob=x"); err == nil {
		t.Fatal("expected error for non-nodus scheme")
	}
}

func TestParseDecodeURLMissingBlob(t *testing.T) {
	_, _, err := parseDecodeURL("nodus://decode?node=n1")
	if err == nil {
		t.Fatal("expected error for missing blob")
	}
	if !strings.Contains(err.Error(), "blob") {
		t.Errorf("error should mention blob, got %q", err.Error())
	}
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd tool && go test ./cli/ -run TestParseDecodeURL`
Expected: FAIL — `undefined: parseDecodeURL`.

- [ ] **Step 3: Write minimal implementation**

Create `tool/cli/decode_url.go`:

```go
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
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd tool && go test ./cli/ -run TestParseDecodeURL -v`
Expected: PASS (all four).

- [ ] **Step 5: Commit**

```bash
git add tool/cli/decode_url.go tool/cli/decode_url_test.go
git commit -m "feat(decode): parse nodus://decode URLs"
```

---

## Task 2: `desktopEntry` — build the `.desktop` contents

**Files:**
- Modify: `tool/cli/decode_url.go`
- Test: `tool/cli/decode_url_test.go`

- [ ] **Step 1: Write the failing test**

Append to `tool/cli/decode_url_test.go`:

```go
func TestDesktopEntry(t *testing.T) {
	s := desktopEntry("/home/u/go/bin/nodus")
	for _, want := range []string{
		"Exec=/home/u/go/bin/nodus decode %u",
		"MimeType=x-scheme-handler/nodus;",
		"Type=Application",
		"NoDisplay=true",
	} {
		if !strings.Contains(s, want) {
			t.Errorf("desktop entry missing %q\ngot:\n%s", want, s)
		}
	}
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd tool && go test ./cli/ -run TestDesktopEntry`
Expected: FAIL — `undefined: desktopEntry`.

- [ ] **Step 3: Write minimal implementation**

Add to `tool/cli/decode_url.go`:

```go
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
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd tool && go test ./cli/ -run TestDesktopEntry -v`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add tool/cli/decode_url.go tool/cli/decode_url_test.go
git commit -m "feat(decode): build .desktop scheme-handler entry"
```

---

## Task 3: pure helpers — `chooseChannel`, `decodeTempPath`, `fallbackBody`

**Files:**
- Modify: `tool/cli/decode_url.go`
- Test: `tool/cli/decode_url_test.go`

- [ ] **Step 1: Write the failing test**

Append to `tool/cli/decode_url_test.go`:

```go
func TestChooseChannel(t *testing.T) {
	cases := []struct {
		tty, zen bool
		want     channel
	}{
		{true, true, channelStdout},
		{true, false, channelStdout},
		{false, true, channelZenity},
		{false, false, channelNotify},
	}
	for _, c := range cases {
		if got := chooseChannel(c.tty, c.zen); got != c.want {
			t.Errorf("chooseChannel(tty=%v,zen=%v) = %v, want %v", c.tty, c.zen, got, c.want)
		}
	}
}

func TestDecodeTempPath(t *testing.T) {
	got := decodeTempPath("/tmp", "panic 30aea41a6208")
	if got != "/tmp/nodus-decode-panic-30aea41a6208.txt" {
		t.Errorf("decodeTempPath = %q", got)
	}
}

func TestFallbackBody(t *testing.T) {
	s := fallbackBody("BLOB")
	if !strings.Contains(s, "no local snapshot") || !strings.Contains(s, "jag decode BLOB") {
		t.Errorf("fallbackBody = %q", s)
	}
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd tool && go test ./cli/ -run 'TestChooseChannel|TestDecodeTempPath|TestFallbackBody'`
Expected: FAIL — `undefined: channel`, `chooseChannel`, `decodeTempPath`, `fallbackBody`.

- [ ] **Step 3: Write minimal implementation**

Add to `tool/cli/decode_url.go` (add `"path/filepath"`, `"strings"` to imports):

```go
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
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd tool && go test ./cli/ -run 'TestChooseChannel|TestDecodeTempPath|TestFallbackBody' -v`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add tool/cli/decode_url.go tool/cli/decode_url_test.go
git commit -m "feat(decode): channel selector + temp-path + fallback-body helpers"
```

---

## Task 4: `decodePresenter` + `osPresenter` — display dispatch

**Files:**
- Modify: `tool/cli/decode_url.go`
- Test: `tool/cli/decode_url_test.go`

- [ ] **Step 1: Write the failing test**

Append to `tool/cli/decode_url_test.go` (add `"bytes"` to the test imports):

```go
// memWriter records files an osPresenter would write.
type memWriter struct{ files map[string][]byte }

func newMemWriter() *memWriter { return &memWriter{files: map[string][]byte{}} }
func (m *memWriter) write(path string, data []byte) error {
	m.files[path] = data
	return nil
}

func TestOSPresenterStdout(t *testing.T) {
	var out bytes.Buffer
	rr := &recordingRunner{}
	p := &osPresenter{out: &out, isTTY: true, hasZenity: true, tmpDir: "/tmp",
		run: rr.runErr, writeFile: newMemWriter().write}
	if err := p.Present("panic n1", "TRACE LINE"); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "TRACE LINE") {
		t.Errorf("stdout = %q", out.String())
	}
	if len(rr.argv) != 0 {
		t.Errorf("TTY path must not exec, ran %v", rr.argv)
	}
}

func TestOSPresenterZenity(t *testing.T) {
	mw := newMemWriter()
	rr := &recordingRunner{}
	p := &osPresenter{out: &bytes.Buffer{}, isTTY: false, hasZenity: true, tmpDir: "/tmp",
		run: rr.runErr, writeFile: mw.write}
	if err := p.Present("panic n1", "TRACE BODY"); err != nil {
		t.Fatal(err)
	}
	tmp := "/tmp/nodus-decode-panic-n1.txt"
	if string(mw.files[tmp]) != "TRACE BODY" {
		t.Errorf("temp file = %q", mw.files[tmp])
	}
	got := strings.Join(rr.argv, " ")
	if !strings.Contains(got, "zenity --text-info") || !strings.Contains(got, "--filename "+tmp) {
		t.Errorf("zenity argv = %q", got)
	}
}

func TestOSPresenterNotify(t *testing.T) {
	mw := newMemWriter()
	rr := &recordingRunner{}
	p := &osPresenter{out: &bytes.Buffer{}, isTTY: false, hasZenity: false, tmpDir: "/tmp",
		run: rr.runErr, writeFile: mw.write}
	if err := p.Present("panic n1", "BODY"); err != nil {
		t.Fatal(err)
	}
	if _, ok := mw.files["/tmp/nodus-decode-panic-n1.txt"]; !ok {
		t.Errorf("notify path should still write the temp file")
	}
	if rr.argv[0] != "notify-send" {
		t.Errorf("expected notify-send, got %v", rr.argv)
	}
}

func TestOSPresenterErrorZenity(t *testing.T) {
	rr := &recordingRunner{}
	p := &osPresenter{out: &bytes.Buffer{}, isTTY: false, hasZenity: true, tmpDir: "/tmp",
		run: rr.runErr, writeFile: newMemWriter().write}
	if err := p.PresentError("decode", "bad URL"); err != nil {
		t.Fatal(err)
	}
	got := strings.Join(rr.argv, " ")
	if !strings.Contains(got, "zenity --error") || !strings.Contains(got, "bad URL") {
		t.Errorf("zenity error argv = %q", got)
	}
}
```

Also append a helper to make `recordingRunner` usable as a `runFn` (Task 4 introduces `runFn`):

```go
// runErr adapts recordingRunner to the runFn seam (records argv, drops output).
func (r *recordingRunner) runErr(name string, args ...string) error {
	_, err := r.Run(name, args...)
	return err
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd tool && go test ./cli/ -run TestOSPresenter`
Expected: FAIL — `undefined: osPresenter`, `runFn`.

- [ ] **Step 3: Write minimal implementation**

Add to `tool/cli/decode_url.go` (add `"io"` to imports):

```go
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
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd tool && go test ./cli/ -run TestOSPresenter -v`
Expected: PASS (all four).

- [ ] **Step 5: Commit**

```bash
git add tool/cli/decode_url.go tool/cli/decode_url_test.go
git commit -m "feat(decode): osPresenter display dispatch (stdout/zenity/notify)"
```

---

## Task 5: `runDecode` — parse → decode → present core

**Files:**
- Modify: `tool/cli/decode_url.go`
- Test: `tool/cli/decode_url_test.go`

- [ ] **Step 1: Write the failing test**

Append to `tool/cli/decode_url_test.go`:

```go
// recPresenter records what runDecode chose to present.
type recPresenter struct {
	kind        string // "ok" or "err"
	title, body string
}

func (p *recPresenter) Present(title, body string) error {
	p.kind, p.title, p.body = "ok", title, body
	return nil
}
func (p *recPresenter) PresentError(title, msg string) error {
	p.kind, p.title, p.body = "err", title, msg
	return nil
}

func TestRunDecodeSuccess(t *testing.T) {
	p := &recPresenter{}
	err := runDecode(p, localDecoder{ok: true}, "nodus://decode?node=n1&blob=B")
	if err != nil {
		t.Fatal(err)
	}
	if p.kind != "ok" || p.title != "panic n1" {
		t.Errorf("kind=%q title=%q", p.kind, p.title)
	}
	if !strings.Contains(p.body, "at main.foo") {
		t.Errorf("body should be decoded trace, got %q", p.body)
	}
}

func TestRunDecodeNoSnapshotFallsBackToBlob(t *testing.T) {
	p := &recPresenter{}
	if err := runDecode(p, localDecoder{ok: false}, "nodus://decode?node=n1&blob=BLOB"); err != nil {
		t.Fatal(err)
	}
	if p.kind != "ok" {
		t.Errorf("decode failure should still Present (not PresentError), got %q", p.kind)
	}
	if !strings.Contains(p.body, "jag decode BLOB") {
		t.Errorf("body should show raw blob fallback, got %q", p.body)
	}
}

func TestRunDecodeNoNodeTitle(t *testing.T) {
	p := &recPresenter{}
	_ = runDecode(p, localDecoder{ok: true}, "nodus://decode?blob=B")
	if p.title != "panic" {
		t.Errorf("title without node = %q, want %q", p.title, "panic")
	}
}

func TestRunDecodeBadURL(t *testing.T) {
	p := &recPresenter{}
	_ = runDecode(p, localDecoder{ok: true}, "https://nope")
	if p.kind != "err" {
		t.Errorf("bad URL should PresentError, got %q", p.kind)
	}
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd tool && go test ./cli/ -run TestRunDecode`
Expected: FAIL — `undefined: runDecode`.

- [ ] **Step 3: Write minimal implementation**

Add to `tool/cli/decode_url.go`:

```go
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
		return p.Present(title, fallbackBody(blob))
	}
	return p.Present(title, trace)
}
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd tool && go test ./cli/ -run TestRunDecode -v`
Expected: PASS (all four).

- [ ] **Step 5: Commit**

```bash
git add tool/cli/decode_url.go tool/cli/decode_url_test.go
git commit -m "feat(decode): runDecode core (parse -> decode -> present)"
```

---

## Task 6: `registerScheme` / `unregisterScheme`

**Files:**
- Modify: `tool/cli/decode_url.go`
- Test: `tool/cli/decode_url_test.go`

- [ ] **Step 1: Write the failing test**

Append to `tool/cli/decode_url_test.go`:

```go
func TestRegisterScheme(t *testing.T) {
	mw := newMemWriter()
	rr := &recordingRunner{}
	var out bytes.Buffer
	err := registerScheme(&out, "/abs/nodus", "/home/u/.local/share/applications", mw.write, rr.runErr)
	if err != nil {
		t.Fatal(err)
	}
	got := string(mw.files["/home/u/.local/share/applications/nodus.desktop"])
	if !strings.Contains(got, "Exec=/abs/nodus decode %u") {
		t.Errorf("written desktop file = %q", got)
	}
	joined := strings.Join(rr.argv, " ")
	// recordingRunner keeps only the last argv; assert update-desktop-database ran.
	if !strings.Contains(joined, "update-desktop-database") {
		t.Errorf("expected update-desktop-database, got %q", joined)
	}
}

// multiRunner records every command (recordingRunner keeps only the last).
type multiRunner struct{ calls [][]string }

func (m *multiRunner) runErr(name string, args ...string) error {
	m.calls = append(m.calls, append([]string{name}, args...))
	return nil
}

func TestRegisterSchemeRunsXdgMime(t *testing.T) {
	mr := &multiRunner{}
	if err := registerScheme(&bytes.Buffer{}, "/abs/nodus", "/apps", newMemWriter().write, mr.runErr); err != nil {
		t.Fatal(err)
	}
	var sawMime bool
	for _, c := range mr.calls {
		if c[0] == "xdg-mime" && strings.Join(c, " ") == "xdg-mime default nodus.desktop x-scheme-handler/nodus" {
			sawMime = true
		}
	}
	if !sawMime {
		t.Errorf("expected xdg-mime default call, got %v", mr.calls)
	}
}

func TestUnregisterSchemeDeletesFile(t *testing.T) {
	deleted := ""
	rm := func(path string) error { deleted = path; return nil }
	mr := &multiRunner{}
	if err := unregisterScheme(&bytes.Buffer{}, "/apps", rm, mr.runErr); err != nil {
		t.Fatal(err)
	}
	if deleted != "/apps/nodus.desktop" {
		t.Errorf("deleted = %q", deleted)
	}
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd tool && go test ./cli/ -run 'TestRegisterScheme|TestUnregisterScheme'`
Expected: FAIL — `undefined: registerScheme`, `unregisterScheme`.

- [ ] **Step 3: Write minimal implementation**

Add to `tool/cli/decode_url.go` (add `"path/filepath"` already present):

```go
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
```

- [ ] **Step 4: Run test to verify it passes**

Run: `cd tool && go test ./cli/ -run 'TestRegisterScheme|TestUnregisterScheme' -v`
Expected: PASS (all three).

- [ ] **Step 5: Commit**

```bash
git add tool/cli/decode_url.go tool/cli/decode_url_test.go
git commit -m "feat(decode): register/unregister the nodus:// OS scheme handler"
```

---

## Task 7: cobra wiring, production seams, root mount, docs

**Files:**
- Modify: `tool/cli/decode_url.go` (command + production wrappers)
- Modify: `tool/cli/root.go` (mount)
- Test: `tool/cli/decode_url_test.go` (root-mount test)
- Modify: `docs/CLI.md`

- [ ] **Step 1: Write the failing test**

Append to `tool/cli/decode_url_test.go`:

```go
func TestRootMountsDecode(t *testing.T) {
	root := NewRootCmd()
	if _, _, err := root.Find([]string{"decode"}); err != nil {
		t.Errorf("root missing \"decode\" command: %v", err)
	}
}

func TestDecodeCmdRejectsRegisterAndUnregister(t *testing.T) {
	root := NewRootCmd()
	root.SetArgs([]string{"decode", "--register", "--unregister"})
	root.SetOut(&bytes.Buffer{})
	root.SetErr(&bytes.Buffer{})
	if err := root.Execute(); err == nil {
		t.Fatal("expected error for --register + --unregister together")
	}
}

func TestDecodeCmdRequiresURL(t *testing.T) {
	root := NewRootCmd()
	root.SetArgs([]string{"decode"})
	root.SetOut(&bytes.Buffer{})
	root.SetErr(&bytes.Buffer{})
	if err := root.Execute(); err == nil {
		t.Fatal("expected error when no URL and no flag given")
	}
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd tool && go test ./cli/ -run 'TestRootMountsDecode|TestDecodeCmd'`
Expected: FAIL — `undefined: newDecodeCmd` (after Step 3 wiring) / decode not mounted.

- [ ] **Step 3: Write minimal implementation**

Add to `tool/cli/decode_url.go` (add imports `"os"`, `"github.com/davidg238/porta/devsdk/exec"`, `"github.com/spf13/cobra"`):

```go
// execRun adapts the production os/exec runner to the runFn seam.
func execRun(name string, args ...string) error {
	_, err := exec.ExecRunner{}.Run(name, args...)
	return err
}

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
		writeFile: func(p string, d []byte) error { return os.WriteFile(p, d, 0o644) },
	}
}

// osLookPath is a package var so a future test can stub it; defaults to exec.LookPath.
var osLookPath = execLookPath

func newDecodeCmd() *cobra.Command {
	var register, unregister bool
	cmd := &cobra.Command{
		Use:   "decode [nodus://decode?node&blob]",
		Short: "Decode a panic from a nodus:// link (OS handler for porta's [decode] links)",
		RunE: func(cmd *cobra.Command, args []string) error {
			if register && unregister {
				return fmt.Errorf("--register and --unregister are mutually exclusive")
			}
			appDir := filepath.Join(os.Getenv("HOME"), ".local", "share", "applications")
			if register {
				exe, err := os.Executable()
				if err != nil {
					return fmt.Errorf("resolve nodus path: %w", err)
				}
				return registerScheme(cmd.OutOrStdout(), exe, appDir, func(p string, d []byte) error { return os.WriteFile(p, d, 0o644) }, execRun)
			}
			if unregister {
				return unregisterScheme(cmd.OutOrStdout(), appDir, os.Remove, execRun)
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
```

Add the `execLookPath` helper at the bottom of `tool/cli/decode_url.go` (wraps `os/exec.LookPath`; import it as `osexec "os/exec"`):

```go
func execLookPath(name string) (string, error) { return osexec.LookPath(name) }
```

Mount it in `tool/cli/root.go` — add to the `root.AddCommand(...)` list:

```go
		newDecodeCmd(),
```

- [ ] **Step 4: Run the full suite + vet + build**

Run: `cd tool && go test ./... && go vet ./... && go build ./cmd/nodus`
Expected: PASS, no vet complaints, builds.

- [ ] **Step 5: Manual smoke (real binary)**

```bash
cd tool && make install
# CLI path (TTY) — decode a real blob from a panic row:
nodus decode "nodus://decode?node=30aea41a6208&blob=BADBLOB"   # prints fallback (no snapshot for junk blob)
# Register the handler, then click a [decode] link in porta:
nodus decode --register
xdg-mime query default x-scheme-handler/nodus                  # -> nodus.desktop
```
Expected: TTY path prints the fallback hint for a junk blob; `--register` writes the
`.desktop` and `xdg-mime query` returns `nodus.desktop`. (Clicking a real
`[decode]` link in porta opens a zenity window with the decoded trace.)

- [ ] **Step 6: Document in `docs/CLI.md`**

Add a `### nodus decode` subsection under the command reference describing:
- `nodus decode <nodus://…>` — opens porta's `[decode ↗]` links; shows the trace
  in the terminal (if run by hand) or a zenity window (when launched by the browser).
- `nodus decode --register` / `--unregister` — install/remove the OS handler;
  note the absolute-path `.desktop` and the one-time browser "Open nodus?" prompt.
- Requires `jag` on PATH and the matching `.snapshot` in the local jag cache
  (i.e. decode on the box that built the image).

- [ ] **Step 7: Commit**

```bash
git add tool/cli/decode_url.go tool/cli/decode_url_test.go tool/cli/root.go docs/CLI.md
git commit -m "feat(decode): nodus decode command + --register, mount in root, docs"
```

---

## Self-Review notes

- **Spec coverage:** command surface (T7), URL parse + percent-decode (T1), reuse jagDecoder (T5), fallback chain TTY/zenity/notify (T3+T4), temp-file for GUI channels (T4), absolute-path `.desktop` (T2+T7), `--register`/`--unregister` (T6+T7), decode-failure→raw-blob (T5), malformed-URL→PresentError (T5), tests for all pure cores + seams (every task). Deferred items (browser toast, clipboard, macOS/Windows) intentionally absent.
- **Types consistent across tasks:** `channel`/`channelStdout|Zenity|Notify`, `runFn`, `writeFn`, `removeFn`, `decodePresenter`, `osPresenter` fields (`out,isTTY,hasZenity,tmpDir,run,writeFile`) — same names used in tests and impl. `recordingRunner.runErr` adapter added in T4 and reused in T6/T7.
- **No placeholders:** every step has concrete code + exact run commands.
```
