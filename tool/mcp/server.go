// Package mcp serves the nodus writable control plane over Streamable HTTP:
// pod_deploy (compile + enqueue a pod's containers) and telemetry_tail
// (cursor-paged reads). It is a thin adapter over tool/deploy and the porta
// apiclient; the SDK is imported as `sdk` to avoid colliding with this package.
package mcp

import (
	"github.com/davidg238/nodus/tool/deploy"
	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/davidg238/porta/devsdk/exec"
)

// reader is the porta surface telemetry_tail needs.
type reader interface {
	QueryTelemetryAfter(sel string, after int64, kind string, limit int) ([]apiclient.DataRow, error)
}

// handlers carries the dependencies the tool handlers close over.
type handlers struct {
	dep deploy.Client
	rd  reader
	ex  *exec.Executor
}

// Compile-time guard: *apiclient.Client must satisfy deploy.Client.
var _ deploy.Client = (*apiclient.Client)(nil)
