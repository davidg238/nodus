# Design: gateway-timeout classification (#16) + forward-gate echo (#15)

Status: approved 2026-06-12 (brainstormed with David; decisions: counter + WARN for #16,
full resolved-policy echo for #15).

Issues: [#16](https://github.com/davidg238/nodus/issues/16),
[#15](https://github.com/davidg238/nodus/issues/15). Root-cause analysis for #16 is in
the issue comment (2026-06-12): the repeated `kind:"panic"` rows are *expected*
TFTP poll/report timeouts (gateway down or WiFi stall) caught by the supervisor's
`catch --trace` sites and shipped as FATAL must-deliver traces — one byte-identical
blob per loop iteration for the length of the outage window. Not OOM, not a reboot
loop, fleet-wide, live on current master.

Shared theme: both changes extend node→gateway observability without flooding
`data_log`. #16 removes a false signal (transient timeouts masquerading as crashes);
#15 adds a missing one (the forward gate's state, today invisible from porta).

## Part 1 — #16: classify expected gateway transients

### Predicate

New pure function in `src/transport.toit` (gateway-exchange errors are transport's
domain):

```toit
/** Whether $e is an expected gateway-window transient (outage/stall), not a bug. */
transient-gateway-error e -> bool
```

Returns true for exactly two proven signatures:

- the SDK's `DEADLINE_EXCEEDED` error (a `with-timeout` cap firing), and
- the tftp package's block-retry exhaustion, matched by prefix `"TFTP: timed out"`.

Everything else — OOM, DNS errors, novel exceptions — remains *unexpected* and keeps
the full trace → `kind:"panic"` path. New failure modes must stay loud.

### Catch sites

Every gateway-window catch stops unconditionally tracing and instead traces only
unexpected errors; transients increment a counter and emit one
`log.warn "gateway window timed out" --tags={"err": e}`. No rate-limiter: the loop
cadence bounds WARNs to a few per minute and they are evictable in the LogRing
(below ERROR), unlike the protected FATAL panics they replace.

Sites (current `src/supervisor.toit` line refs):

1. always-on poll window (`run-always-on`, ~`:402`)
2. always-on flush window (`run-always-on`, ~`:410`)
3. deep-sleep poll (`~:124`) and its flush path
4. `flush-telemetry_`'s internal catch (~`:611`) — a third blob source (the data WRQ)

Mechanism sketch (exact `catch` flag form — boolean vs lambda `--trace` — to be
confirmed against the pinned SDK during implementation; both shapes work):

```toit
e := catch --trace=(: not transient-gateway-error it):
  with-timeout POLL-CAP: ...
if e and transient-gateway-error e:
  poll-timeouts++
  log.warn "gateway window timed out" --tags={"err": e}
```

### `poll_timeouts` health counter

Cumulative since boot. Always-on: a `run-always-on` local spanning the loop's
lifetime. Deep-sleep: per-wake process, so effectively 0/1 — still meaningful.
Threaded into the report's `health` block as `poll_timeouts` (int).

porta stores `health` verbatim, so the gateway persists and serves the field with
**zero porta schema change**. Surfacing it in porta's UI / `nodus monitor` is an
optional follow-up, not part of this work. Value: distinguishes "node up but could
not reach gateway" from "node down/asleep" after the fact.

Note the inherent delivery gap: during a full outage no report arrives at all; the
counter tells the story on the first report after recovery.

## Part 2 — #15: echo the resolved forward policy in `node_config`

### Field shape (wire)

`build-node-config` (`src/node_config.toit`) gains `--forward/Map` and emits the
resolved policy in wire form — int log level mapped to its lowercase token via the
existing `level-token`; `every_s` passes through when present:

```json
"node_config": {
  "mode": "always-on",
  "loop_sleep_s": 60,
  "name": "fwkb",
  "forward": {
    "print":     {"on": true},
    "log":       {"on": true, "level": "warn"},
    "telemetry": {"on": false, "every_s": 300}
  }
}
```

The echo is the *resolved* policy (`load-forward-policy`), so an unprovisioned node
echoes the all-off default — a silently-off gate becomes visible, which is the point
of #15.

### Echo triggers

Everywhere `node_config` is echoed today (cold boot, set-mode/set-name change,
commanded-reboot wake) **plus**: a successful `set-forward` apply marks the same
echo-pending state, so the gateway view flips within one report cycle.

### porta coordination

porta stores `node_config` verbatim (`UpdateNodeConfig`) and already serves it on
the node detail API — no porta change required to persist or serve `forward`.
Deliverable: a short brief `docs/specs/porta-coordination-forward-echo.md` for the
porta side (field shape, semantics, suggested display in web UI / monitor), same
pattern as the loop-sleep brief. Display work is porta's call; nothing here blocks
on it. `nodus set-forward` convergence-confirm against the echo is a possible later
CLI follow-up, enabled by this shape but out of scope.

## Testing

Host suites (TDD, run from package root):

- `transient-gateway-error`: DEADLINE_EXCEEDED → true; `"TFTP: timed out at block 1
  after 12 retries"` → true; OOM/arbitrary strings/objects → false.
- `build-node-config --forward`: shape, level-token mapping, `every_s` passthrough,
  all-off default echo.
- set-forward apply marks echo-pending (bucket-level, like the #13 regression test
  in `tests/forward_policy_test.toit`).
- Counter threading into the report body where host-testable (pure report builder).

HW acceptance (bench, fwkb):

1. Reflash fwkb with the new firmware.
2. Stop porta briefly → **no new `kind:"panic"` rows** in `data_log`; serial shows
   the WARN lines.
3. Restart porta → node detail shows `health.poll_timeouts > 0`.
4. `nodus set-forward …` → `node_config.forward` flips at the gateway within one
   report; reboot → echo still correct (persisted policy).

## Sequencing

#16 first, then #15 — separate branches/commits, one spec (shared theme and
touchpoints). porta #17 is unaffected: `kind:"panic"` stays allowlisted; real
panics must still deliver.
