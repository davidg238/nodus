package cli

import (
	"bufio"
	"bytes"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/davidg238/nodus/tool/build"
	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/davidg238/porta/devsdk/exec"
	"github.com/spf13/cobra"
)

// deployOpts collects the knobs for a `porta run` deployment.
type deployOpts struct {
	Name      string
	Lifecycle string // run-once | run-loop
	Triggers  []string
	Runlevel  int
	PowerMode string // "" → leave unchanged
}

// runDeploy is the testable core of `porta run`: SDK guard (read the node's
// reported sdk via the API, compare against the local toolchain), local build,
// then deliver the image + enqueue run via the control-plane API. force skips
// the SDK match refusal (but not the unknown-identity block). The server stamps
// issued_by="api".
func runDeploy(out io.Writer, c *apiclient.Client, ex *exec.Executor, sel, appPath string, opts deployOpts, force bool) error {
	_, sdk, err := c.NodeIdentity(sel)
	if err != nil {
		return err
	}
	if sdk == "" {
		return fmt.Errorf("node %s hasn't reported its firmware identity yet — wait for a check-in (or flash it via `nodus flash`) before deploying", sel)
	}
	active, err := build.SDKVersion(ex)
	if err != nil {
		return err
	}
	if !force {
		if err := build.CheckSDK(sdk, active); err != nil {
			return err
		}
	}
	img, snapPath, cleanup, err := build.Build(ex, appPath)
	if err != nil {
		return err
	}
	defer cleanup()
	cmdID, nodeID, size, err := c.Install(sel, opts.Name, bytes.NewReader(img), apiclient.InstallOpts{
		Lifecycle: opts.Lifecycle, Runlevel: opts.Runlevel, Triggers: opts.Triggers,
	})
	if err != nil {
		return err
	}
	fmt.Fprintf(out, "%s: built %s (%d B), enqueued run (command #%d)\n", nodeID, opts.Name, size, cmdID)
	if _, rerr := build.RetainSnapshot(ex, snapPath); rerr != nil {
		fmt.Fprintf(out, "warning: snapshot not retained for panic decode: %v\n", rerr)
	}
	if opts.PowerMode != "" {
		if _, _, err := c.Command(sel, "set-power-mode", map[string]any{"mode": opts.PowerMode}); err != nil {
			return err
		}
	}
	return nil
}

// validateDeployOpts fails fast on a bad lifecycle / trigger / power-mode BEFORE
// the multi-second compile. The grammar mirrors porta's command.TriggersFromFlags
// and the run/power-mode validators; the server re-validates authoritatively.
func validateDeployOpts(opts deployOpts) error {
	switch opts.Lifecycle {
	case "", "run-once", "run-loop":
	default:
		return fmt.Errorf("invalid lifecycle %q (expected run-once or run-loop)", opts.Lifecycle)
	}
	switch opts.PowerMode {
	case "", "deep-sleep", "always-on":
	default:
		return fmt.Errorf("invalid power mode %q (expected deep-sleep or always-on)", opts.PowerMode)
	}
	for _, spec := range opts.Triggers {
		eq := strings.Index(spec, "=")
		if eq < 0 {
			if spec != "boot" {
				return fmt.Errorf("unknown trigger: %s", spec)
			}
			continue
		}
		typ := spec[:eq]
		if _, err := strconv.ParseInt(spec[eq+1:], 10, 64); err != nil {
			return fmt.Errorf("invalid trigger value: %s", spec)
		}
		switch typ {
		case "interval", "install", "gpio-high", "gpio-low", "gpio-touch":
		default:
			return fmt.Errorf("unknown trigger: %s", typ)
		}
	}
	return nil
}

func newRunCmd() *cobra.Command {
	var device string
	var opts deployOpts
	var force, verbose bool
	cmd := &cobra.Command{
		Use:   "run <app.toit>",
		Short: "Compile a Toit app, relocate it, and deploy it to a node (jag-run analog)",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			appPath := args[0]
			if !strings.HasSuffix(appPath, ".toit") {
				return fmt.Errorf("expected a .toit source file, got %q", appPath)
			}
			if opts.Name == "" {
				base := filepath.Base(appPath)
				opts.Name = strings.TrimSuffix(base, filepath.Ext(base))
			}
			// Prompt for the two run-shape answers; flags win when set.
			if opts.Lifecycle == "" {
				opts.Lifecycle = promptChoice("Lifecycle", []string{"run-once", "run-loop"}, "run-once")
			}
			if len(opts.Triggers) == 0 {
				opts.Triggers = promptTriggers()
			}
			if err := validateDeployOpts(opts); err != nil {
				return err
			}
			c := apiclient.New(serverURL())
			ex := exec.NewExecutor(newRunner(cmd.OutOrStdout(), verbose), cmd.OutOrStdout(), verbose)
			return runDeploy(cmd.OutOrStdout(), c, ex, device, appPath, opts, force)
		},
	}
	deviceFlag(cmd, &device)
	cmd.Flags().StringVar(&opts.Name, "name", "", "container name (default: source file stem)")
	cmd.Flags().StringVar(&opts.Lifecycle, "lifecycle", "", "run-once or run-loop (prompted if unset)")
	cmd.Flags().StringArrayVar(&opts.Triggers, "trigger", nil, "trigger spec (boot, gpio-high=21, …); prompted if unset")
	cmd.Flags().IntVar(&opts.Runlevel, "runlevel", 3, "container start order (default 3)")
	cmd.Flags().StringVar(&opts.PowerMode, "power-mode", "", "deep-sleep or always-on (optional)")
	cmd.Flags().BoolVar(&force, "force", false, "deploy even if the build SDK differs from the node's")
	cmd.Flags().BoolVarP(&verbose, "verbose", "v", false, "stream every underlying tool call")
	return cmd
}

// promptChoice asks the user to pick from options, returning def on empty input.
func promptChoice(label string, options []string, def string) string {
	fmt.Printf("%s %v [%s]: ", label, options, def)
	var in string
	fmt.Scanln(&in)
	in = strings.TrimSpace(in)
	for _, o := range options {
		if in == o {
			return o
		}
	}
	return def
}

// promptTriggers asks for a space-separated trigger list (empty → none).
func promptTriggers() []string {
	fmt.Print("Triggers (space-separated: boot, gpio-high=21, …; empty = none): ")
	line, _ := bufio.NewReader(os.Stdin).ReadString('\n')
	line = strings.TrimSpace(line)
	if line == "" {
		return nil
	}
	return strings.Fields(line)
}
