// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"fmt"
	"time"

	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/spf13/cobra"
)

// maxLoopSleepS mirrors src/node_config.toit MAX-LOOP-SLEEP-S (client-side fail-fast).
const maxLoopSleepS = 600

// buildSetModeArgs assembles + validates the set-mode wire args client-side
// (fail fast before enqueueing; the node re-validates authoritatively). minAwake
// of 0 means "unset" → omitted so the node applies its default. loopSleep of 0
// means "unset" → omitted so the node leaves its stored always-on cadence.
func buildSetModeArgs(mode string, minAwake, maxAwake, maxAsleep, loopSleep int) (map[string]any, error) {
	switch mode {
	case "always-on":
		args := map[string]any{"mode": "always-on"}
		if loopSleep > 0 {
			if loopSleep > maxLoopSleepS {
				return nil, fmt.Errorf("--sleep (%d) must be <= %d seconds", loopSleep, maxLoopSleepS)
			}
			args["loop_sleep_s"] = loopSleep
		}
		return args, nil
	case "deep-sleep":
		if loopSleep > 0 {
			return nil, fmt.Errorf("--sleep is for always-on; deep-sleep cadence is --max-asleep")
		}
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

// convergeArgsFor returns the subset of set-mode args whose echo the node matches
// immediately. always-on loop_sleep_s is excluded: it is read once at boot (Option A,
// apply-on-reboot), so until the node reboots it correctly echoes the *in-effect*
// cadence, not the freshly-stored one — waiting for it to converge would always time
// out. Every other field (mode, the deep-sleep knobs) echoes on the next poll.
func convergeArgsFor(modeArgs map[string]any) map[string]any {
	out := map[string]any{}
	for k, v := range modeArgs {
		if k == "loop_sleep_s" {
			continue
		}
		out[k] = v
	}
	return out
}

func newModeCmd() *cobra.Command {
	var device, minAwake, maxAwake, maxAsleep, sleep string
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
			sl, err := parseOptDurationSeconds(sleep)
			if err != nil {
				return fmt.Errorf("--sleep: %w", err)
			}
			modeArgs, err := buildSetModeArgs(args[0], int(mn), int(mx), int(as), int(sl))
			if err != nil {
				return err
			}
			c := apiclient.New(serverURL())
			id, _, err := c.Command(device, "set-mode", modeArgs)
			if err != nil {
				return err
			}
			fmt.Fprintf(cmd.OutOrStdout(), "%s: enqueued set-mode %s (command #%d)\n", device, args[0], id)
			if sleepS, ok := modeArgs["loop_sleep_s"]; ok {
				fmt.Fprintf(cmd.OutOrStdout(), "%s: loop_sleep_s=%v stored — applies on next reboot (issue a reboot to apply now)\n", device, sleepS)
			}
			return waitConverge(cmd.OutOrStdout(), c, device, convergeArgsFor(modeArgs), 30, 2*time.Second)
		},
	}
	deviceFlag(cmd, &device)
	cmd.Flags().StringVar(&minAwake, "min-awake", "", "deep-sleep settle floor, jag-style duration (e.g. 5s; node default 5s)")
	cmd.Flags().StringVar(&maxAwake, "max-awake", "", "deep-sleep awake ceiling, jag-style duration (e.g. 20s; required for deep-sleep)")
	cmd.Flags().StringVar(&maxAsleep, "max-asleep", "", "deep-sleep cadence, jag-style duration (e.g. 5m, 2h; required for deep-sleep)")
	cmd.Flags().StringVar(&sleep, "sleep", "", "always-on loop sleep, jag-style duration (e.g. 60s, 5m; optional)")
	return cmd
}
