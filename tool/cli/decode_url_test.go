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
	s := fallbackBody("BLOB")
	if !strings.Contains(s, "no local snapshot") || !strings.Contains(s, "jag decode BLOB") {
		t.Errorf("fallbackBody = %q", s)
	}
}
