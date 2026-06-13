// Copyright (c) 2026 Ekorau LLC

package mcp

import (
	"context"

	"github.com/davidg238/nodus/tool/deploy"
	"github.com/davidg238/nodus/tool/pod"
	sdk "github.com/modelcontextprotocol/go-sdk/mcp"
)

type podDeployInput struct {
	PodPath string `json:"pod_path" jsonschema:"path on Machine A's working tree to the pod YAML"`
	Node    string `json:"node" jsonschema:"porta node selector (id or name)"`
	Force   bool   `json:"force,omitempty" jsonschema:"deploy even if the build SDK differs from the node's"`
}

type podDeployOutput struct {
	Node       string                   `json:"node,omitempty"`
	Containers []deploy.ContainerResult `json:"containers,omitempty"`
	Error      *deploy.ToolError        `json:"error,omitempty"`
}

func (h *handlers) podDeploy(ctx context.Context, _ *sdk.CallToolRequest, in podDeployInput) (*sdk.CallToolResult, podDeployOutput, error) {
	p, err := pod.Parse(in.PodPath)
	if err != nil {
		te := &deploy.ToolError{Code: "pod_invalid", Message: err.Error()}
		return &sdk.CallToolResult{IsError: true}, podDeployOutput{Error: te}, nil
	}
	specs := make([]deploy.ContainerSpec, len(p.Containers))
	for i, c := range p.Containers {
		specs[i] = deploy.ContainerSpec{Name: c.Name, Entrypoint: c.Entrypoint, Lifecycle: c.Lifecycle, Triggers: c.Triggers, Runlevel: c.Runlevel}
	}
	res, err := deploy.Deploy(h.ex, h.dep, in.Node, p.SDKVersion, specs, in.Force)
	if err != nil {
		// Deploy returns *deploy.ToolError on guard failure; the fallback guards
		// against a future Deploy that returns a plain error.
		te, ok := err.(*deploy.ToolError)
		if !ok {
			te = &deploy.ToolError{Code: "enqueue_failed", Message: err.Error()}
		}
		return &sdk.CallToolResult{IsError: true}, podDeployOutput{Error: te}, nil
	}
	return nil, podDeployOutput{Node: res.Node, Containers: res.Containers}, nil
}
