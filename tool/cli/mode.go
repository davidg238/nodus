package cli

import (
	"fmt"
	"time"

	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/spf13/cobra"
)

// buildSetModeArgs assembles + validates the set-mode wire args client-side
// (fail fast before enqueueing; the node re-validates authoritatively). minAwake
// of 0 means "unset" → omitted so the node applies its default.
func buildSetModeArgs(mode string, minAwake, maxAwake, maxAsleep int) (map[string]any, error) {
	switch mode {
	case "always-on":
		return map[string]any{"mode": "always-on"}, nil
	case "deep-sleep":
		if maxAwake <= 0 || maxAsleep <= 0 {
			return nil, fmt.Errorf("deep-sleep requires --max-awake and --max-asleep (positive seconds)")
		}
		args := map[string]any{"mode": "deep-sleep", "max_awake_s": maxAwake, "max_asleep_s": maxAsleep}
		if minAwake > 0 {
			if minAwake > maxAwake {
				return nil, fmt.Errorf("--min-awake (%d) must be <= --max-awake (%d)", minAwake, maxAwake)
			}
			args["min_awake_s"] = minAwake
		}
		return args, nil
	default:
		return nil, fmt.Errorf("invalid mode %q (expected always-on or deep-sleep)", mode)
	}
}

func newModeCmd() *cobra.Command {
	var device, minAwake, maxAwake, maxAsleep string
	cmd := &cobra.Command{
		Use:   "mode <always-on|deep-sleep>",
		Short: "Set a node's power mode (atomic; confirms convergence)",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			mn, err := parseOptDurationSeconds(minAwake)
			if err != nil {
				return fmt.Errorf("--min-awake: %w", err)
			}
			mx, err := parseOptDurationSeconds(maxAwake)
			if err != nil {
				return fmt.Errorf("--max-awake: %w", err)
			}
			as, err := parseOptDurationSeconds(maxAsleep)
			if err != nil {
				return fmt.Errorf("--max-asleep: %w", err)
			}
			modeArgs, err := buildSetModeArgs(args[0], int(mn), int(mx), int(as))
			if err != nil {
				return err
			}
			c := apiclient.New(serverURL())
			id, _, err := c.Command(device, "set-mode", modeArgs)
			if err != nil {
				return err
			}
			fmt.Fprintf(cmd.OutOrStdout(), "%s: enqueued set-mode %s (command #%d)\n", device, args[0], id)
			return waitConverge(cmd.OutOrStdout(), c, device, map[string]any{"mode": args[0]}, 30, 2*time.Second)
		},
	}
	deviceFlag(cmd, &device)
	cmd.Flags().StringVar(&minAwake, "min-awake", "", "deep-sleep settle floor, jag-style duration (e.g. 5s; node default 5s)")
	cmd.Flags().StringVar(&maxAwake, "max-awake", "", "deep-sleep awake ceiling, jag-style duration (e.g. 20s; required for deep-sleep)")
	cmd.Flags().StringVar(&maxAsleep, "max-asleep", "", "deep-sleep cadence, jag-style duration (e.g. 5m, 2h; required for deep-sleep)")
	return cmd
}
