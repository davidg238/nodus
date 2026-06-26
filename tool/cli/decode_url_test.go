// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"bytes"
	"errors"
	"strings"
	"testing"
)

// runErr adapts recordingRunner (from decode_test.go) to the runFn seam.
func (r *recordingRunner) runErr(name string, args ...string) error {
	_, err := r.Run(name, args...)
	return err
}

// memWriter records files an osPresenter / registerScheme would write.
type memWriter struct{ files map[string][]byte }

func newMemWriter() *memWriter { return &memWriter{files: map[string][]byte{}} }
func (m *memWriter) write(path string, data []byte) error {
	m.files[path] = data
	return nil
}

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
	// Unparseable blob → surface the decoder's own error, plus the raw blob.
	s := fallbackBody("BLOB", errors.New("no snapshot"))
	if !strings.Contains(s, "jag decode failed: no snapshot") || !strings.Contains(s, "jag decode BLOB") {
		t.Errorf("fallbackBody = %q", s)
	}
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

// multiRunner records every command (recordingRunner keeps only the last).
type multiRunner struct{ calls [][]string }

func (m *multiRunner) runErr(name string, args ...string) error {
	m.calls = append(m.calls, append([]string{name}, args...))
	return nil
}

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
	if !strings.Contains(strings.Join(rr.argv, " "), "update-desktop-database") {
		t.Errorf("expected update-desktop-database, got %q", strings.Join(rr.argv, " "))
	}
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
