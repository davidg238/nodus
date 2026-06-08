# nodus `nodus://decode` URL-scheme handler (`nodus decode`)

Date: 2026-06-07
Status: handoff from porta (not started)
Counterpart: porta `feat/panic-decode-link`, merged to porta master @cdbc01e,
deployed to gw85224-01 as porta 0.5.3.

## Context

porta's web Logs panel now renders a `[decode ↗]` link on every `panic`
telemetry row. Clicking it asks the OS to open a `nodus://decode?…` URL. porta
only **emits** the link; nodus owns the OS handler and the actual decode. The
contract is documented in porta's `docs/DEVSDK.md` (section
"`nodus://decode` URL scheme"). Full rationale lives in porta at
`docs/superpowers/{specs,plans}/2026-06-07-panic-decode-link*`.

This is dev-tool work in the nodus repo (the `nodus` command, which imports
`github.com/davidg238/porta/devsdk`). No firmware change.

## The contract porta emits

```
nodus://decode?node=<node-id>&blob=<url-encoded base64 panic message>
```

- `node` — porta node id (hex EUI), for labelling / optional fallback lookups.
- `blob` — the raw base64 panic message from the `data_log` row, URL-encoded
  (base64's `+ / =` are percent-encoded; standard query parsing undoes it).

## What to build

1. **`nodus decode <url>` command** — parse the `nodus://decode?…` URL,
   percent-decode `blob` back to the base64 panic message, then run `jag decode`
   against the local snapshot cache. jag resolves the matching `.snapshot` by the
   program uuid embedded in the message, so **no sdk/crc hint is needed** in the
   URL.

2. **OS scheme registration (Linux dev boxes)** — ship/install a `.desktop` file:

   ```ini
   [Desktop Entry]
   Type=Application
   Name=nodus decode
   Exec=nodus decode %u
   MimeType=x-scheme-handler/nodus;
   NoDisplay=true
   ```

   then register:

   ```bash
   xdg-mime default nodus.desktop x-scheme-handler/nodus
   update-desktop-database ~/.local/share/applications
   ```

   (macOS `Info.plist` `CFBundleURLTypes` / Windows registry are out of scope —
   dev boxes are Linux.)

3. **Local display UX** — show the decoded trace locally: a popup/window (or
   terminal) on the dev box, with a copy-to-clipboard button. **No write-back to
   porta** — the decoded text stays on the dev box.

## Constraints / decisions (from the porta brainstorm — don't re-litigate)

- Decode is **local-only**; snapshots are **not** centralized in porta. (Centralizing
  snapshots + showing decoded traces inside the porta web UI for all viewers is a
  deferred "sidecar/annotation" option — explicitly NOT this work.)
- The reader is assumed to be at the box that built the image, so the matching
  snapshot is already in the local jag cache.
- The blob rides **inline** in the URL (no callback to porta). Accepted for Linux
  dev boxes given the high `%u` length ceiling.
- First click triggers a one-time browser "Open nodus?" confirmation — expected.

## Suggested approach

brainstorm → spec → plan → TDD, same discipline as the porta side. Likely fits
alongside the existing panic-capture work (`docs/plans/2026-06-03-panic-capture.md`)
and the nodus dev-tool plans.
