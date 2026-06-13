// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"fmt"
	"strings"
	"testing"
)

// errRunner fails every command — stands in for a machine without `toit` on PATH.
type errRunner struct{}

func (errRunner) Run(name string, args ...string) ([]byte, error) {
	return nil, fmt.Errorf("exec: %q: not found", name)
}

func TestDeriveVersion(t *testing.T) {
	cases := []struct {
		name        string
		revision    string
		vcsTime     string
		modified    bool
		mainVersion string
		wantVer     string
		wantDate    string
	}{
		{
			name:     "clean vcs build",
			revision: "abcdef1234567890",
			vcsTime:  "2026-06-07T15:10:00Z",
			modified: false,
			wantVer:  "abcdef123456",
			wantDate: "2026-06-07T15:10:00Z",
		},
		{
			name:     "dirty working tree marks -dirty",
			revision: "abcdef1234567890",
			vcsTime:  "2026-06-07T15:10:00Z",
			modified: true,
			wantVer:  "abcdef123456-dirty",
			wantDate: "2026-06-07T15:10:00Z",
		},
		{
			name:        "no vcs info falls back to module version",
			mainVersion: "v1.2.3",
			wantVer:     "v1.2.3",
			wantDate:    "unknown",
		},
		{
			name:        "no vcs and devel module falls back to dev",
			mainVersion: "(devel)",
			wantVer:     "dev",
			wantDate:    "unknown",
		},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			ver, date := deriveVersion(c.revision, c.vcsTime, c.modified, c.mainVersion)
			if ver != c.wantVer {
				t.Errorf("version = %q, want %q", ver, c.wantVer)
			}
			if date != c.wantDate {
				t.Errorf("date = %q, want %q", date, c.wantDate)
			}
		})
	}
}

func TestResolveVersion(t *testing.T) {
	// An injected (ldflags) version wins over the commit hash, but build date
	// still comes from VCS.
	ver, date := resolveVersion("v0.1.0", "abcdef1234567890", "2026-06-07T15:10:00Z", false, "(devel)")
	if ver != "v0.1.0" {
		t.Errorf("version = %q, want injected %q", ver, "v0.1.0")
	}
	if date != "2026-06-07T15:10:00Z" {
		t.Errorf("date = %q, want VCS time", date)
	}

	// No injected version → falls through to the commit-hash logic.
	ver, _ = resolveVersion("", "abcdef1234567890", "2026-06-07T15:10:00Z", false, "(devel)")
	if ver != "abcdef123456" {
		t.Errorf("version = %q, want commit fallback %q", ver, "abcdef123456")
	}
}

func TestFormatVersion(t *testing.T) {
	out := formatVersion(versionInfo{
		Version:    "abcdef123456",
		SDKVersion: "v2.0.0-alpha.192",
		BuildDate:  "2026-06-07T15:10:00Z",
	})
	for _, want := range []string{
		"Version:         abcdef123456",
		"SDK version:     v2.0.0-alpha.192",
		"Build date:      2026-06-07T15:10:00Z",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("output missing %q\ngot:\n%s", want, out)
		}
	}
}

func TestSDKVersionFromToit(t *testing.T) {
	got := sdkVersion(stubRunner{sdk: "v2.0.0-alpha.192"})
	if got != "v2.0.0-alpha.192" {
		t.Errorf("sdkVersion = %q, want %q", got, "v2.0.0-alpha.192")
	}
}

func TestSDKVersionWhenToitMissing(t *testing.T) {
	got := sdkVersion(errRunner{})
	if !strings.Contains(got, "unknown") {
		t.Errorf("sdkVersion = %q, want it to mention 'unknown'", got)
	}
}

func TestRootMountsVersion(t *testing.T) {
	root := NewRootCmd()
	if _, _, err := root.Find([]string{"version"}); err != nil {
		t.Errorf("root missing \"version\" command: %v", err)
	}
}
