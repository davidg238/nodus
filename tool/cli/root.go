// Copyright (c) 2026 Ekorau LLC

// Package cli is the nodus dev-tool command tree (peer to jag): the Toit-specific
// verbs (run/monitor/panic/flash) built on porta/devsdk. Neutral fleet ops
// (scan/device/log/ping/container) stay on the `porta` binary.
package cli

import (
	"context"
	"os"
	"os/signal"
	"syscall"

	"github.com/spf13/cobra"
)

// NewRootCmd builds the nodus command tree.
func NewRootCmd() *cobra.Command {
	root := &cobra.Command{
		Use:   "nodus",
		Short: "nodus — Toit dev tool for porta nodes (compile, deploy, flash, decode)",
	}
	root.PersistentFlags().StringVar(&serverFlag, "server", "",
		"porta server base URL (default $PORTA_SERVER or http://localhost:6970)")
	root.AddCommand(
		newRunCmd(),
		newModeCmd(),
		newRenameCmd(),
		newMonitorCmd(),
		newPanicCmd(),
		newFlashCmd(),
		newMCPCmd(),
		newVersionCmd(),
		newDecodeCmd(),
	)
	return root
}

// Execute runs the nodus CLI; the root context cancels on SIGINT/SIGTERM so
// `monitor --follow` exits cleanly.
func Execute() error {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	return NewRootCmd().ExecuteContext(ctx)
}
