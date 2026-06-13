// Copyright (c) 2026 Ekorau LLC

package cli

import "github.com/spf13/cobra"

// deviceFlag adds and reads the shared -d/--device flag (node name or MAC).
func deviceFlag(cmd *cobra.Command, dst *string) {
	cmd.Flags().StringVarP(dst, "device", "d", "", "node name or MAC")
	cmd.MarkFlagRequired("device")
}
