// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"github.com/davidg238/nodus/tool/mcp"
	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/davidg238/porta/devsdk/exec"
	"github.com/spf13/cobra"
)

// newMCPCmd serves the writable MCP control plane (pod_deploy + telemetry_tail)
// over Streamable HTTP. Bind --addr to the Tailscale tailnet interface; the
// tailnet (+ Tailscale ACLs) is the auth boundary for this writable surface.
func newMCPCmd() *cobra.Command {
	var (
		addr    string
		verbose bool
	)
	cmd := &cobra.Command{
		Use:   "mcp",
		Short: "Serve the writable MCP control plane over Streamable HTTP (Tailscale-gated)",
		Long: "Serves pod_deploy + telemetry_tail to an agent. Bind --addr to the tailnet, " +
			"e.g. --addr $(tailscale ip -4):7777, and gate the port with Tailscale ACLs.",
		RunE: func(cmd *cobra.Command, args []string) error {
			api := apiclient.New(serverURL())
			ex := exec.NewExecutor(newRunner(cmd.OutOrStdout(), verbose), cmd.OutOrStdout(), false)
			srv := mcp.NewServer(api, ex)
			return mcp.ListenAndServe(srv, addr, cmd.OutOrStdout())
		},
	}
	cmd.Flags().StringVar(&addr, "addr", "100.64.0.1:7777", "tailnet listen address (host:port)")
	cmd.Flags().BoolVarP(&verbose, "verbose", "v", false, "stream every underlying tool call")
	return cmd
}
