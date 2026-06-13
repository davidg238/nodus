// Copyright (c) 2026 Ekorau LLC

// Package deploy is the shared compile→install core behind both `nodus run`
// (single container) and the MCP pod_deploy tool (N containers). It runs the
// SDK guard once, then deploys each container best-effort, returning structured
// per-container results. It does not print.
package deploy

import (
	"bytes"
	"io"

	"github.com/davidg238/nodus/tool/build"
	"github.com/davidg238/porta/devsdk/apiclient"
	"github.com/davidg238/porta/devsdk/exec"
)

// ToolError is a structured, agent-legible failure: a stable code plus a
// human message and optional detail (e.g. compiler stderr).
type ToolError struct {
	Code    string `json:"code"`
	Message string `json:"message"`
	Detail  string `json:"detail,omitempty"`
}

func (e *ToolError) Error() string { return e.Message }

// ContainerSpec is one unit to deploy. Entrypoint is an absolute path.
type ContainerSpec struct {
	Name       string
	Entrypoint string
	Lifecycle  string
	Triggers   []string
	Runlevel   int
}

// ContainerResult is the per-container outcome. Status is "enqueued" | "failed".
type ContainerResult struct {
	Name          string     `json:"name"`
	Status        string     `json:"status"`
	CommandID     int64      `json:"command_id,omitempty"`
	Size          int64      `json:"size,omitempty"`
	RetainWarning string     `json:"retain_warning,omitempty"`
	Err           *ToolError `json:"error,omitempty"`
}

// Result is the whole deploy outcome.
type Result struct {
	Node       string            `json:"node"`
	Containers []ContainerResult `json:"containers"`
}

// Client is the porta control-plane surface Deploy needs; *apiclient.Client
// satisfies it.
type Client interface {
	NodeIdentity(sel string) (chip, sdk string, err error)
	Install(sel, name string, image io.Reader, opts apiclient.InstallOpts) (int64, string, int64, error)
}

// Deploy runs the SDK guard once, then deploys each spec best-effort. A guard
// failure returns (Result{}, *ToolError). Otherwise every spec yields a
// ContainerResult (some may carry Err); the returned error is nil.
//
// declaredSDK is the pod's optional sdk-version; when set it must equal the
// active toolchain SDK (unless force). force also skips the node-vs-toolchain
// SDK match (but never the unknown-identity block).
func Deploy(ex *exec.Executor, c Client, sel, declaredSDK string, specs []ContainerSpec, force bool) (Result, error) {
	_, nodeSDK, err := c.NodeIdentity(sel)
	if err != nil {
		return Result{}, &ToolError{Code: "node_not_found", Message: "node lookup failed for " + sel, Detail: err.Error()}
	}
	if nodeSDK == "" {
		return Result{}, &ToolError{Code: "node_unknown_identity", Message: "node " + sel + " hasn't reported its firmware identity yet — wait for a check-in (or flash it) before deploying"}
	}
	// SDKVersion is read even under force — it's required to compile, so a
	// broken toolchain blocks a forced deploy too (force only relaxes SDK *matching*).
	active, err := build.SDKVersion(ex)
	if err != nil {
		return Result{}, &ToolError{Code: "toolchain_error", Message: "could not read the local toolchain SDK version", Detail: err.Error()}
	}
	if declaredSDK != "" && declaredSDK != active && !force {
		return Result{}, &ToolError{Code: "sdk_mismatch", Message: "pod declares sdk-version " + declaredSDK + " but the local toolchain is " + active + " (use force to override)"}
	}
	if !force {
		if err := build.CheckSDK(nodeSDK, active); err != nil {
			return Result{}, &ToolError{Code: "sdk_mismatch", Message: err.Error()}
		}
	}

	res := Result{Node: sel, Containers: make([]ContainerResult, 0, len(specs))}
	for _, s := range specs {
		img, snap, cleanup, err := build.Build(ex, s.Entrypoint)
		if err != nil {
			res.Containers = append(res.Containers, ContainerResult{Name: s.Name, Status: "failed",
				Err: &ToolError{Code: "compile_failed", Message: "failed to build " + s.Name, Detail: err.Error()}})
			continue
		}
		cmdID, nodeID, size, err := c.Install(sel, s.Name, bytes.NewReader(img), apiclient.InstallOpts{
			Lifecycle: s.Lifecycle, Runlevel: s.Runlevel, Triggers: s.Triggers,
		})
		cr := ContainerResult{Name: s.Name}
		if err != nil {
			cr.Status = "failed"
			cr.Err = &ToolError{Code: "enqueue_failed", Message: "failed to enqueue " + s.Name, Detail: err.Error()}
		} else {
			cr.Status = "enqueued"
			cr.CommandID = cmdID
			cr.Size = size
			if nodeID != "" {
				res.Node = nodeID
			}
			if _, rerr := build.RetainSnapshot(ex, snap); rerr != nil {
				cr.RetainWarning = "snapshot not retained for panic decode: " + rerr.Error()
			}
		}
		cleanup()
		res.Containers = append(res.Containers, cr)
	}
	return res, nil
}
