// Copyright (c) 2026 Ekorau LLC

// Package mcp serves the nodus writable control plane over Streamable HTTP:
// pod_deploy (compile + enqueue a pod's containers) and telemetry_tail
// (cursor-paged reads). It is a thin adapter over tool/deploy and the porta
// apiclient; the SDK is imported as `sdk` to avoid colliding with this package.
package mcp

import (
	"fmt"
	"io"
	"net"
	"net/http"

	"github.com/davidg238/nodus/tool/deploy"
	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/davidg238/porta/devsdk/exec"
	sdk "github.com/modelcontextprotocol/go-sdk/mcp"
)

// cgnat is the Tailscale CGNAT range 100.64.0.0/10 — the tailnet address space
// the writable control plane should bind to.
var cgnat = func() *net.IPNet {
	_, n, _ := net.ParseCIDR("100.64.0.0/10")
	return n
}()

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

// NewServer builds the MCP server with both tools registered. The same
// *apiclient.Client satisfies both deploy.Client and the reader interface.
func NewServer(api *apiclient.Client, ex *exec.Executor) *sdk.Server {
	h := &handlers{dep: api, rd: api, ex: ex}
	s := sdk.NewServer(&sdk.Implementation{Name: "nodus", Version: "v1"}, nil)
	sdk.AddTool(s, &sdk.Tool{
		Name:        "pod_deploy",
		Description: "Compile a pod's containers with the pinned Toit SDK and enqueue installs on a node (additive, fire-and-enqueue). Returns per-container command ids; the node converges on its own poll cadence.",
	}, h.podDeploy)
	sdk.AddTool(s, &sdk.Tool{
		Name:        "telemetry_tail",
		Description: "Read a node's telemetry rows after a cursor (ts_us). Returns rows plus next_after_us for incremental polling.",
	}, h.telemetryTail)
	return s
}

// ListenAndServe serves the MCP server over Streamable HTTP on addr. It warns
// (does not fail) when addr is not on the Tailscale CGNAT range, since the
// tailnet is the intended auth boundary for this writable surface.
func ListenAndServe(s *sdk.Server, addr string, out io.Writer) error {
	if !isTailnetAddr(addr) {
		fmt.Fprintf(out, "warning: %s is not a Tailscale tailnet address (100.64.0.0/10); the writable control plane should bind to the tailnet (e.g. --addr $(tailscale ip -4):PORT)\n", addr)
	}
	handler := sdk.NewStreamableHTTPHandler(func(*http.Request) *sdk.Server { return s }, nil)
	fmt.Fprintf(out, "nodus mcp serving on %s\n", addr)
	// No graceful shutdown: this is a CLI-lifetime server; Ctrl-C suffices.
	return http.ListenAndServe(addr, handler)
}

// isTailnetAddr reports whether host:port's host is in the Tailscale CGNAT range.
func isTailnetAddr(addr string) bool {
	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		host = addr
	}
	ip := net.ParseIP(host)
	return ip != nil && cgnat.Contains(ip)
}
