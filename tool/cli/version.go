package cli

import (
	"fmt"
	"runtime/debug"
	"strings"

	"github.com/davidg238/porta/devsdk/exec"
	"github.com/spf13/cobra"
)

// versionInfo is the data shown by `nodus version` — mirrors `jag version`.
type versionInfo struct {
	Version    string // nodus build (git revision, or module version)
	SDKVersion string // active Toit SDK (`toit version`)
	BuildDate  string // VCS commit time of the build
}

// deriveVersion turns Go build info into a displayable version + build date.
// A VCS revision (stamped by `go build`/`go install` inside a repo) is preferred,
// short-formed to 12 chars and suffixed "-dirty" for an uncommitted working tree.
// Without VCS info it falls back to the module version, then to "dev".
func deriveVersion(revision, vcsTime string, modified bool, mainVersion string) (version, buildDate string) {
	switch {
	case revision != "":
		version = revision
		if len(version) > 12 {
			version = version[:12]
		}
		if modified {
			version += "-dirty"
		}
	case mainVersion != "" && mainVersion != "(devel)":
		version = mainVersion
	default:
		version = "dev"
	}
	buildDate = vcsTime
	if buildDate == "" {
		buildDate = "unknown"
	}
	return version, buildDate
}

// formatVersion renders the three fields with jag's column alignment.
func formatVersion(v versionInfo) string {
	return fmt.Sprintf("%-17s%s\n%-17s%s\n%-17s%s\n",
		"Version:", v.Version,
		"SDK version:", v.SDKVersion,
		"Build date:", v.BuildDate)
}

// sdkVersion returns the active Toit SDK (`toit version`), or an "unknown" note
// when the toolchain is not installed — `nodus version` must never hard-fail.
// The runner is called directly (not via Executor) so the output stays clean.
func sdkVersion(r exec.Runner) string {
	sdk, err := r.Run("toit", "version")
	if err != nil {
		return "unknown (toit not on PATH)"
	}
	return strings.TrimSpace(string(sdk))
}

// gatherVersion reads Go build info + the Toit SDK into a versionInfo.
func gatherVersion(r exec.Runner) versionInfo {
	var revision, vcsTime, mainVersion string
	var modified bool
	if bi, ok := debug.ReadBuildInfo(); ok {
		mainVersion = bi.Main.Version
		for _, s := range bi.Settings {
			switch s.Key {
			case "vcs.revision":
				revision = s.Value
			case "vcs.time":
				vcsTime = s.Value
			case "vcs.modified":
				modified = s.Value == "true"
			}
		}
	}
	version, buildDate := deriveVersion(revision, vcsTime, modified, mainVersion)
	return versionInfo{Version: version, SDKVersion: sdkVersion(r), BuildDate: buildDate}
}

func newVersionCmd() *cobra.Command {
	return &cobra.Command{
		Use:   "version",
		Short: "Print the nodus build, active Toit SDK, and build date",
		Args:  cobra.NoArgs,
		RunE: func(cmd *cobra.Command, _ []string) error {
			fmt.Fprint(cmd.OutOrStdout(), formatVersion(gatherVersion(exec.ExecRunner{})))
			return nil
		},
	}
}
