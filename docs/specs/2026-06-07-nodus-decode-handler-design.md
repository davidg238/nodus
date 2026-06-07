# `nodus decode` — `nodus://decode` URL-scheme handler (design)

Date: 2026-06-07
Status: design (approved) — ready for implementation plan
Counterpart: porta `feat/panic-decode-link`, merged to porta master @cdbc01e,
deployed to gw85224-01 as porta 0.5.3.
Handoff plan: `docs/plans/2026-06-07-nodus-decode-handler.md`

## Context

porta's web Logs panel renders a `[decode ↗]` link on every `panic` telemetry
row. Clicking it asks the OS to open a `nodus://decode?…` URL. porta only
**emits** the link; nodus owns the OS handler and the actual decode. This is
dev-tool work in the nodus repo (the `nodus` command, which imports
`github.com/davidg238/porta/devsdk`). **No firmware change. No porta change.**

The decode engine already exists: `tool/cli/decode.go` `jagDecoder` shells out to
`jag decode <blob>`, which resolves the matching `.snapshot` by the program UUID
embedded in the blob (no sdk/crc hint needed). This work is URL-parsing + display
+ OS registration glue over that engine.

## The contract porta emits

```
nodus://decode?node=<node-id>&blob=<url-encoded base64 panic message>
```

- `node` — porta node id (hex EUI), for labelling. Optional in practice.
- `blob` — the raw base64 panic message from the `data_log` row, URL-encoded
  (base64's `+ / =` are percent-encoded; standard query parsing undoes it).

## Decisions (settled in brainstorm 2026-06-07)

1. **Architecture: `nodus://` scheme handler, nodus draws the display.** A
   custom-scheme handler is one-way / fire-and-forget — the OS launches
   `nodus decode %u` detached, and there is **no channel back to the browser
   tab**. So nodus cannot push a toast into Chrome; it owns the display itself.
   (An in-browser toast + JS copy button would require a different design — a
   localhost HTTP decode server the porta page fetches — which means a porta-side
   rewrite, a persistent local daemon, and CORS. Explicitly **deferred**, not
   this work.)
2. **Display = fallback chain** (browser-launched has no TTY):
   `isTTY → stdout; else zenity --text-info window; else notify-send + temp file`.
   Never silently drop the trace.
3. **Registration = `nodus decode --register`** flag (+ `--unregister`): writes
   the `.desktop`, runs `xdg-mime` + `update-desktop-database`, self-installing.
4. **Linux/X11 dev boxes only.** macOS `Info.plist` / Windows registry are out of
   scope (per the handoff).

## Command surface

One new leaf command `nodus decode`:

| Invocation | Behaviour |
|---|---|
| `nodus decode <nodus://…>` | parse → decode → display |
| `nodus decode --register` | install the OS scheme handler, print actions, exit |
| `nodus decode --unregister` | remove the handler + `.desktop`, exit |

`--register`/`--unregister` take no URL. Passing both a URL and `--register` is an
error (do one thing). No URL and no flag → usage error.

## Components & seams

New file `tool/cli/decode_url.go` (command wiring + glue). Reuses `jagDecoder`
(`panicDecoder`) from `decode.go`. Pure, host-testable cores:

- `parseDecodeURL(raw string) (node, blob string, err error)`
  Validates `scheme == "nodus"`; requires non-empty `blob`; `net/url` query
  parsing auto-percent-decodes. Wrong scheme / missing blob → descriptive error.

- `desktopEntry(exePath string) string`
  Builds the `.desktop` contents with `Exec=<exePath> decode %u`. The **absolute**
  binary path (from `os.Executable()`) is baked in deliberately: GNOME/browser
  launches do not source `~/.bashrc`, so a bare `nodus` on `Exec` would often not
  resolve.

- `chooseChannel(isTTY, hasZenity bool) channel`
  Pure selector returning an enum `channelStdout | channelZenity | channelNotify`.
  Matrix: TTY→stdout; ¬TTY∧zenity→zenity; ¬TTY∧¬zenity→notify.

- `runDecode(out io.Writer, p decodePresenter, dec panicDecoder, url string) error`
  The testable core: parse → `dec.Decode(blob)` → present. On decode **failure**
  (no local snapshot) present the **raw blob + "decode where the image was built"
  hint** (mirrors `renderPanic`), not an error exit — the operator may decode
  elsewhere.

Display seam:

```go
type decodePresenter interface {
    Present(title, body string) error   // success trace OR raw-blob fallback
    PresentError(title, msg string) error
}
```

- Production `osPresenter` picks the channel via `chooseChannel(isatty(stdout),
  haveZenity())` and runs the matching I/O. Because the existing `exec.Runner`
  seam (`CombinedOutput`, no stdin) cannot pipe a body, both GUI channels write
  the trace to a temp file `/tmp/nodus-decode-<node>.txt` first:
  - **stdout:** `fmt.Fprintln(out, body)`.
  - **zenity:** write temp file → `zenity --text-info --filename=<tmp> --title=<title>`;
    errors via `zenity --error --text=<msg>`.
  - **notify:** write temp file → `notify-send <title> "trace written to <tmp>"`.

  Exec goes through `exec.Runner` (same seam as `jagDecoder`), so it is injectable
  and the unit tests use a fake. The temp-file path is built by a small pure helper
  (`decodeTempPath(node) string`) so it is assertable.
- Tests inject a `fakePresenter` recording `(channel-ish call, title, body)` to
  assert selection + content without a real GUI.

`title` = `"panic " + node` (or just `"panic"` when node absent).

## Registration

`registerScheme(exePath string, w fileWriter, r exec.Runner) error`:
1. `desktopEntry(exePath)` → write `~/.local/share/applications/nodus.desktop`.
2. `xdg-mime default nodus.desktop x-scheme-handler/nodus`.
3. `update-desktop-database ~/.local/share/applications`.
4. Print each action.

`unregisterScheme` removes the default association (best-effort) and deletes the
`.desktop`. File writes go through a `fileWriter` seam; the `xdg-*` calls through
`exec.Runner` — both fakeable. The `.desktop` body (`desktopEntry`) is unit-tested;
the filesystem + `xdg-*` exec edges stay thin.

`.desktop` template:

```ini
[Desktop Entry]
Type=Application
Name=nodus decode
Exec=<abs-nodus> decode %u
MimeType=x-scheme-handler/nodus;
NoDisplay=true
```

## Error handling

- Malformed/empty URL, wrong scheme, missing `blob` → descriptive error. If no TTY,
  also surface via `PresentError` (zenity `--error` / tempfile+notify) so a
  bad click isn't silent.
- `jag decode` failure → **not** a hard error: present raw blob + build-where hint.
- `--register` with `xdg-mime`/`update-desktop-database` absent → clear error
  naming the missing tool.

## Testing (TDD)

`tool/cli/decode_url_test.go`:
- `parseDecodeURL`: valid; wrong scheme; missing blob; percent-encoded `+ / =`
  round-trips to exact base64; extra/absent `node`.
- `desktopEntry`: contains `Exec=<abs> decode %u`, the mime line, `NoDisplay=true`.
- `chooseChannel`: full 2×2 matrix.
- `runDecode`: success → presenter gets decoded trace; decode-failure → presenter
  gets raw blob + hint; bad URL → `PresentError`.
- `registerScheme`: writes expected file body + issues the two `xdg-*` commands
  (fake writer + fake runner).

GUI exec, real filesystem, and `os.Executable()` resolution are the thin
uncovered edges.

## Out of scope (deferred)

- In-browser toast + JS copy button (localhost decode-server design; needs porta
  change + daemon + CORS).
- One-click clipboard copy (no `xclip`/`xsel`/`wl-copy` on the box; zenity window
  text is select-and-copy).
- macOS / Windows scheme registration.
- Centralizing snapshots in porta / showing decoded traces in the porta UI.
