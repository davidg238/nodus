// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"fmt"
	"strings"
	"time"

	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/spf13/cobra"
)

func newRenameCmd() *cobra.Command {
	var device, name string
	cmd := &cobra.Command{
		Use:   "rename",
		Short: "Set a node's name (node-owned; porta mirrors it)",
		RunE: func(cmd *cobra.Command, args []string) error {
			if strings.TrimSpace(name) == "" {
				return fmt.Errorf("--name must not be empty")
			}
			c := apiclient.New(serverURL())
			id, _, err := c.Command(device, "set-name", map[string]any{"name": name})
			if err != nil {
				return err
			}
			fmt.Fprintf(cmd.OutOrStdout(), "%s: enqueued set-name %q (command #%d)\n", device, name, id)
			return waitConverge(cmd.OutOrStdout(), c, device, map[string]any{"name": name}, 30, 2*time.Second)
		},
	}
	deviceFlag(cmd, &device)
	cmd.Flags().StringVar(&name, "name", "", "new node name")
	cmd.MarkFlagRequired("name")
	return cmd
}
