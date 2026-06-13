// Copyright (c) 2026 Ekorau LLC

package mcp

import (
	"context"

	sdk "github.com/modelcontextprotocol/go-sdk/mcp"
)

type telemetryTailInput struct {
	Node    string `json:"node" jsonschema:"porta node selector (id or name)"`
	Kind    string `json:"kind,omitempty" jsonschema:"optional filter: log, metric, panic, reset"`
	AfterUs int64  `json:"after_us,omitempty" jsonschema:"cursor: return rows with ts_us greater than this (0 = from start)"`
	Limit   int    `json:"limit,omitempty" jsonschema:"max rows (default 100)"`
}

type telemetryRow struct {
	TSUs      int64  `json:"ts_us"`
	Kind      string `json:"kind"`
	Name      string `json:"name,omitempty"`
	Value     any    `json:"value,omitempty"`
	Text      string `json:"text,omitempty"`
	ValueType string `json:"value_type,omitempty"`
}

type telemetryTailOutput struct {
	Rows        []telemetryRow `json:"rows"`
	NextAfterUs int64          `json:"next_after_us"`
}

func (h *handlers) telemetryTail(ctx context.Context, _ *sdk.CallToolRequest, in telemetryTailInput) (*sdk.CallToolResult, telemetryTailOutput, error) {
	limit := in.Limit
	if limit <= 0 {
		limit = 100
	}
	rows, err := h.rd.QueryTelemetryAfter(in.Node, in.AfterUs, in.Kind, limit)
	if err != nil {
		return &sdk.CallToolResult{
			IsError: true,
			Content: []sdk.Content{&sdk.TextContent{Text: "telemetry read failed for " + in.Node + ": " + err.Error()}},
		}, telemetryTailOutput{NextAfterUs: in.AfterUs}, nil
	}
	out := telemetryTailOutput{NextAfterUs: in.AfterUs, Rows: make([]telemetryRow, 0, len(rows))}
	for _, r := range rows {
		out.Rows = append(out.Rows, telemetryRow{
			TSUs: r.TS, Kind: r.Kind, Name: r.Name, Value: r.Value, Text: r.Text, ValueType: r.ValueType,
		})
		if r.TS > out.NextAfterUs {
			out.NextAfterUs = r.TS
		}
	}
	return nil, out, nil
}
