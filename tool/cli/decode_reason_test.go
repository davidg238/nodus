// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/davidg238/porta/devsdk/apiclient"
)

// sampleBlob is a real Toit panic trace blob. Its embedded program uuid is
// sampleUUID; the message decodes (as plain text) to a TFTP report rejection.
const sampleBlob = "WyNVBVVYU1UQdjIuMC4wLWFscGhhLjE5MlNVAFskVSNVEHHmtML3FV7Chygmyj9kpZNbI1UEVUVTVQlFWENFUFRJT05TVVxURlRQOiBwZWVyIGVycm9yIDIgYXQgYmxvY2sgMTogcmVwb3J0OiBiYWQganNvbjogaW52YWxpZCBjaGFyYWN0ZXIgJ3snIGFmdGVyIHRvcC1sZXZlbCB2YWx1ZVsjVQJVU1sjVSFbI2wAAAADVUZVAGwAAIDjWyNsAAAAA1VGVQFsAACC6lsjbAAAAANVRlUCSX8lWyNsAAAAA1VGVQNsAACCDFsjbAAAAANVRlUEbAAAhoVbI2wAAAADVUZVBWwAAIbQWyNsAAAAA1VGVQZsAACGbFsjbAAAAANVRlUHbAABKfJbI2wAAAADVUZVCEkbjFsjbAAAAANVRlUJSRwcWyNsAAAAA1VGVQpJQIxbI2wAAAADVUZVC0lAo1sjbAAAAANVRlUMSUB+WyNsAAAAA1VGVQ1JHFNbI2wAAAADVUZVDkkSNVsjbAAAAANVRlUPbAAA0gBbI2wAAAADVUZVEGwAANIyWyNsAAAAA1VGVRFJVotbI2wAAAADVUZVEklWU1sjbAAAAANVRlUTSRJOWyNsAAAAA1VGVRRJQIxbI2wAAAADVUZVFUlAo1sjbAAAAANVRlUWSUB+WyNsAAAAA1VGVRdJE2dbI2wAAAADVUZVGEkG2VsjbAAAAANVRlUZST6iWyNsAAAAA1VGVRpJQIxbI2wAAAADVUZVG0lAo1sjbAAAAANVRlUcbAAA09BbI2wAAAADVUZVHWwAANPoWyNsAAAAA1VGVR5sAADTDFsjbAAAAANVRlUfbAAA05RbI2wAAAADVUZVIEk+uw=="

const sampleUUID = "71e6b4c2-f715-5ec2-8728-26ca3f64a593"

func TestProgramUUIDExtractsFromBlob(t *testing.T) {
	got, ok := programUUID(sampleBlob)
	if !ok {
		t.Fatal("expected to extract a program uuid")
	}
	if got != sampleUUID {
		t.Errorf("uuid = %q, want %q", got, sampleUUID)
	}
}

func TestProgramUUIDUnparseable(t *testing.T) {
	if _, ok := programUUID("not-a-real-blob"); ok {
		t.Error("expected ok=false for an unparseable blob")
	}
}

// failingDecoder always fails, simulating a missing/mismatched snapshot.
type failingDecoder struct{ err error }

func (d failingDecoder) Decode(string) (string, error) { return "", d.err }

func TestRenderPanicSnapshotNotRetained(t *testing.T) {
	t.Setenv("PORTA_SNAPSHOT_DIR", t.TempDir()) // empty cache

	var b bytes.Buffer
	renderPanic(&b, apiclient.DataRow{TS: 100, Kind: "panic", Text: sampleBlob},
		failingDecoder{err: errors.New("no snapshot")})
	s := b.String()
	if !strings.Contains(s, "not retained") || !strings.Contains(s, sampleUUID) {
		t.Errorf("expected a 'not retained' hint naming %s, got:\n%s", sampleUUID, s)
	}
}

func TestRenderPanicSnapshotPresentSurfacesDecoderError(t *testing.T) {
	cache := t.TempDir()
	t.Setenv("PORTA_SNAPSHOT_DIR", cache)
	// Snapshot IS retained, but decode fails for another reason.
	if err := os.WriteFile(filepath.Join(cache, sampleUUID+".snapshot"), []byte("snap"), 0o600); err != nil {
		t.Fatal(err)
	}

	var b bytes.Buffer
	renderPanic(&b, apiclient.DataRow{TS: 100, Kind: "panic", Text: sampleBlob},
		failingDecoder{err: errors.New("sdk version mismatch")})
	s := b.String()
	if strings.Contains(s, "not retained") {
		t.Errorf("snapshot is present; should not claim 'not retained':\n%s", s)
	}
	if !strings.Contains(s, "sdk version mismatch") {
		t.Errorf("expected the real decoder error surfaced, got:\n%s", s)
	}
}
