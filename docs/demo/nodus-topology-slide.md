# nodus ⇄ porta — topology

```
  dev box                        gateway                    node
  ───────                        ───────                    ────
  nodus CLI ───── HTTP :6970 ───▶ porta ◀──── UDP :6969 ───▶ ESP32
  flash · run ·                  Go + SQLite                 supervisor
  monitor · decode               + htmx + HTTP API           ("the keeper")
       │                                                     + Toit containers
       └─────────── USB flash (firmware + config) ──────────────▶

  porta ⇄ node planes:   commands ↓   ·   images ↓ (TFTP)   ·   telemetry ↑

  Two repos — nodus (firmware src/ + dev tool) and porta (gateway) —
  never import each other; coupled only over the wire.
```
