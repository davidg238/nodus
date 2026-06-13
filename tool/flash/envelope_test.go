// Copyright (c) 2026 Ekorau LLC

package flash

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestEnvelopeURL(t *testing.T) {
	got := envelopeURL("esp32", "v2.0.0-alpha.192")
	if !strings.Contains(got, "/v2.0.0-alpha.192/firmware-esp32.envelope.gz") {
		t.Errorf("url = %q", got)
	}
}

func TestEnvelopeCacheDirHonorsEnv(t *testing.T) {
	t.Setenv("NODUS_ENVELOPE_DIR", "/tmp/envcache")
	if got := envelopeCacheDir("v1"); got != filepath.Join("/tmp/envcache", "v1") {
		t.Errorf("dir = %q", got)
	}
}

func TestFetchEnvelopeCacheHit(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("NODUS_ENVELOPE_DIR", dir)
	cached := filepath.Join(dir, "v2.0.0-alpha.192", "firmware-esp32.envelope")
	if err := os.MkdirAll(filepath.Dir(cached), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(cached, []byte("ENV"), 0o600); err != nil {
		t.Fatal(err)
	}
	// nil executor would panic only if a download were attempted; a cache hit must not.
	got, err := FetchEnvelope(nil, "esp32", "v2.0.0-alpha.192")
	if err != nil || got != cached {
		t.Fatalf("cache hit: got (%q,%v), want (%q,nil)", got, err, cached)
	}
}
