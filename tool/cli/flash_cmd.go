// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"github.com/davidg238/nodus/tool/build"
	"github.com/davidg238/nodus/tool/flash"
	"github.com/davidg238/porta/devsdk/exec"
	"github.com/spf13/cobra"
)

func newFlashCmd() *cobra.Command {
	var o flash.Opts
	var verbose bool
	cmd := &cobra.Command{
		Use:   "flash",
		Short: "Flash + provision a blank ESP32 over serial (WiFi + gateway address)",
		RunE: func(cmd *cobra.Command, _ []string) error {
			// The streamingRunner owns all child output (tees live when verbose), so the
			// Executor must NOT also echo it — verbose=false here, matching newRunCmd. Passing
			// verbose would double-print every tool call (the bug C2 fixed in c2f7c65).
			ex := exec.NewExecutor(newRunner(cmd.OutOrStdout(), verbose), cmd.OutOrStdout(), false)
			if o.SDK == "" {
				v, err := build.SDKVersion(ex)
				if err != nil {
					return err
				}
				o.SDK = v
			}
			if o.Chip == "" {
				o.Chip = "esp32"
			}
			if o.Supervisor == "" {
				o.Supervisor = "src/supervisor.toit"
			}
			return flash.Flash(ex, cmd.OutOrStdout(), o)
		},
	}
	cmd.Flags().StringVar(&o.Port, "port", "/dev/ttyUSB0", "serial port")
	cmd.Flags().StringVar(&o.Chip, "chip", "", "target chip (default esp32)")
	cmd.Flags().StringVar(&o.SDK, "sdk", "", "SDK version (default: local `toit version`)")
	cmd.Flags().StringVar(&o.SSID, "ssid", "", "WiFi SSID")
	cmd.Flags().StringVar(&o.PSK, "psk", "", "WiFi password")
	cmd.Flags().StringVar(&o.Gateway, "gateway", "", "gateway address host[:port] (default port 6969)")
	cmd.Flags().StringVar(&o.Supervisor, "supervisor", "", "supervisor source (default src/supervisor.toit)")
	cmd.Flags().BoolVarP(&verbose, "verbose", "v", false, "stream every underlying tool call")
	cmd.MarkFlagRequired("ssid")
	cmd.MarkFlagRequired("psk")
	cmd.MarkFlagRequired("gateway")
	return cmd
}
