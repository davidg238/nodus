# hello

The trivial smoke-test payload, delivered over TFTP. Prints `delivered tick N` once per
second forever — the serial heartbeat proves that the delivered, chip-relocated image
actually ran. Used as a baseline managed app in hardware tests.

- **Entrypoint:** `hello.toit`
- **Lifecycle:** loops forever; deployed either as `run-loop`, or as `run-once --trigger boot` for a quick smoke test.
- **Dependencies:** none — does not even import `nodus`; compiled standalone (no `package.yaml`).
- **Hardware:** none.

```bash
nodus run examples/hello/hello.toit -d <node> --lifecycle run-once --trigger boot -v
```
