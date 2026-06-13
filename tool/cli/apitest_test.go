// Copyright (c) 2026 Ekorau LLC

package cli

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

// recordedInstall / recordedCommand capture what the client POSTed.
type recordedInstall struct {
	Name      string
	Lifecycle string
	Runlevel  string
	Triggers  []string
	ImageLen  int
}
type recordedCommand struct {
	Verb string
	Args map[string]any
}

// fakeAPI is an httptest server mimicking the porta control-plane endpoints the
// apiclient hits. It serves a configurable identity + telemetry and records writes.
type fakeAPI struct {
	*httptest.Server
	t        *testing.T
	chip     string
	sdk      string
	rows     []map[string]any // wire-shaped telemetry rows (for monitor E2E, Task 8)
	installs []recordedInstall
	commands []recordedCommand
}

func newFakeAPI(t *testing.T) *fakeAPI {
	t.Helper()
	f := &fakeAPI{t: t}
	mux := http.NewServeMux()
	mux.HandleFunc("/api/nodes/", func(w http.ResponseWriter, r *http.Request) {
		path := strings.TrimPrefix(r.URL.Path, "/api/nodes/")
		switch {
		case strings.HasSuffix(path, "/containers") && r.Method == http.MethodPost:
			f.handleInstall(w, r)
		case strings.HasSuffix(path, "/commands") && r.Method == http.MethodPost:
			f.handleCommand(w, r)
		case strings.HasSuffix(path, "/telemetry") && r.Method == http.MethodGet:
			writeEnvelope(w, map[string]any{"rows": f.rows})
		case r.Method == http.MethodGet: // GET .../{sel} → identity
			writeEnvelope(w, map[string]any{"chip": f.chip, "sdk": f.sdk})
		default:
			http.Error(w, `{"ok":false,"error":"unhandled"}`, http.StatusNotFound)
		}
	})
	f.Server = httptest.NewServer(mux)
	t.Cleanup(f.Server.Close)
	return f
}

func writeEnvelope(w http.ResponseWriter, data any) {
	raw, _ := json.Marshal(data)
	_ = json.NewEncoder(w).Encode(map[string]any{"ok": true, "data": json.RawMessage(raw)})
}

func (f *fakeAPI) handleInstall(w http.ResponseWriter, r *http.Request) {
	if err := r.ParseMultipartForm(1 << 20); err != nil {
		f.t.Fatalf("parse multipart: %v", err)
	}
	rec := recordedInstall{
		Name:      r.FormValue("name"),
		Lifecycle: r.FormValue("lifecycle"),
		Runlevel:  r.FormValue("runlevel"),
		Triggers:  r.MultipartForm.Value["trigger"],
	}
	if fh := r.MultipartForm.File["image"]; len(fh) > 0 {
		file, _ := fh[0].Open()
		b, _ := io.ReadAll(file)
		rec.ImageLen = len(b)
		file.Close()
	}
	f.installs = append(f.installs, rec)
	writeEnvelope(w, map[string]any{"command_id": 1, "node_id": "aabbccddeeff", "size": rec.ImageLen})
}

func (f *fakeAPI) handleCommand(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Verb string          `json:"verb"`
		Args json.RawMessage `json:"args"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		f.t.Fatalf("decode command: %v", err)
	}
	args := map[string]any{}
	_ = json.Unmarshal(body.Args, &args)
	f.commands = append(f.commands, recordedCommand{Verb: body.Verb, Args: args})
	writeEnvelope(w, map[string]any{"command_id": 2, "node_id": "aabbccddeeff"})
}
