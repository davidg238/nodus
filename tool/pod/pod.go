// Copyright (c) 2026 Ekorau LLC

// Package pod parses the nodus pod-spec subset (the Artemis pod-specification
// format, restricted to runtime-deployable fields) into a typed, validated Pod.
// Flash-time fields (connections, firmware-envelope, partitions, max-offline)
// and non-path containers (snapshot/git) are rejected, not silently ignored,
// so a malformed pod surfaces as an error to the caller (and the agent).
package pod

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"

	yaml "go.yaml.in/yaml/v3"
)

// Pod is a validated pod spec. Containers are sorted by name for determinism.
type Pod struct {
	Name       string
	SDKVersion string
	Containers []Container
}

// Container is one runtime container; Entrypoint is resolved to an absolute path.
type Container struct {
	Name       string
	Entrypoint string
	Lifecycle  string // run-once | run-loop
	Triggers   []string
	Runlevel   int
}

type rawPod struct {
	Schema     string                  `yaml:"$schema"`
	Version    int                     `yaml:"version"`
	Name       string                  `yaml:"name"`
	SDKVersion string                  `yaml:"sdk-version"`
	Containers map[string]rawContainer `yaml:"containers"`
}

type rawContainer struct {
	Entrypoint string   `yaml:"entrypoint"`
	Lifecycle  string   `yaml:"lifecycle"`
	Triggers   []string `yaml:"triggers"`
	Runlevel   int      `yaml:"runlevel"`
}

// Parse reads, strict-decodes, and validates a pod file. Entrypoints are
// resolved relative to the pod file's directory.
func Parse(path string) (Pod, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return Pod{}, fmt.Errorf("read pod %s: %w", path, err)
	}
	dec := yaml.NewDecoder(bytes.NewReader(data))
	dec.KnownFields(true) // reject unsupported / flash-time keys
	var raw rawPod
	if err := dec.Decode(&raw); err != nil {
		return Pod{}, fmt.Errorf("invalid pod %s: %w", path, err)
	}
	if raw.Version != 0 && raw.Version != 1 {
		return Pod{}, fmt.Errorf("invalid pod %s: unsupported pod-spec version %d (want 1)", path, raw.Version)
	}
	if len(raw.Containers) == 0 {
		return Pod{}, fmt.Errorf("invalid pod %s: no containers", path)
	}
	dir := filepath.Dir(path)
	p := Pod{Name: raw.Name, SDKVersion: raw.SDKVersion}
	for name, rc := range raw.Containers {
		if rc.Entrypoint == "" {
			return Pod{}, fmt.Errorf("container %q: entrypoint is required", name)
		}
		switch rc.Lifecycle {
		case "run-once", "run-loop":
		default:
			return Pod{}, fmt.Errorf("container %q: lifecycle must be run-once or run-loop, got %q", name, rc.Lifecycle)
		}
		if err := validateTriggers(rc.Triggers); err != nil {
			return Pod{}, fmt.Errorf("container %q: %w", name, err)
		}
		// runlevel 0 (absent) defaults to the normal start order 3; the nodus
		// supervisor uses positive runlevels, so there is no explicit 0 to preserve.
		rl := rc.Runlevel
		if rl == 0 {
			rl = 3
		}
		p.Containers = append(p.Containers, Container{
			Name:       name,
			Entrypoint: filepath.Join(dir, rc.Entrypoint),
			Lifecycle:  rc.Lifecycle,
			Triggers:   rc.Triggers,
			Runlevel:   rl,
		})
	}
	sort.Slice(p.Containers, func(i, j int) bool { return p.Containers[i].Name < p.Containers[j].Name })
	return p, nil
}

// validateTriggers mirrors the cli flag grammar (boot, or <type>=<int>).
func validateTriggers(triggers []string) error {
	for _, spec := range triggers {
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
