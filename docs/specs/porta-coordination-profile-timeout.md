# porta coordination — `duration_s` on `profile_session` + derived lazy-timeout status

**From:** nodus (node side) — *proposes*
**To:** porta (gateway side) — *owns `PROTOCOL.md`, the store, and the profile views*
**Date:** 2026-06-28
**Status:** ✅ **Implemented & ratified by porta (2026-06-28) — see §4.**
Node side is specced in `docs/design/2026-06-28-profile-node-side-design.md`
(brainstorm approved; plan/impl to follow). **No wire-protocol change, no ingest change.**

---

## 0. Why

porta's `profile` verb is done end-to-end on the gateway: it arms a `profile_session`,
ingests a result blob via `profile?id=<mac>` WRQ, and serves it (CLI/web/API). The
node-side design (this brief's companion) makes nodus honour the verb **cooperatively**:
only an app that links the opt-in profiling shim actually runs the Toit profiler and
submits a blob.

That cooperation creates one observable gap. An app that **does not** link the shim
(or a node on firmware that predates the shim) will be armed by `profile start` but
will **never submit a result**. By deliberate design (locked decision: *honest log +
lazy timeout, no nack, no capability flag, no new wire field*), the node sends nothing
back in that case. So porta's `profile_session` for that node stays **armed forever**,
indistinguishable from a profile that is simply still running.

The node stays honest in its own logs (`profile: armed <app> run=<id> dur=<n>s`), but
porta has no way to *show an operator* that an armed session has gone stale. This brief
is the porta half that closes that gap — **derivation only, no new data on the wire.**

---

## 1. What changed node-side (context only — no porta action)

- Supervisor honours `profile start`/`stop`: sets/clears a `ProfileControlService` goal;
  the catch-all that previously mislabelled unknown verbs as "applied" now logs honestly.
- An app links `nodus.profiling`'s `profilable "app"` shim to actually profile + submit.
- An app **without** the shim is armed but submits nothing — the case this brief covers.

None of this changes the wire: porta still sends `profile start`/`stop` exactly as it
does today (`internal/command/command.go` `Profile`), and the result still arrives as a
raw blob WRQ to `profile?id=<mac>`. **porta needs no ingest or codec change.**

---

## 2. The ask (porta-side)

Two small, **storage-and-presentation-only** changes:

### 2.1 Persist `duration_s` on the `profile_session` row

`profile start` already carries `duration_s` on the wire (porta sets it in
`command.Profile`). Capture it on the armed session row so porta knows the expected
window length. (Today the session row tracks the node, label, and `started_at`; this
adds the commanded duration.)

| Column | Type | Meaning |
|--------|------|---------|
| `duration_s` | int ≥ 0 | commanded profile window, seconds, from the `start` args (0 = open/continuous) |

### 2.2 Derive a lazy "stale / timed-out — no result" status in the views

In the web / CLI / API profile views, when a session is **armed with no result yet** and
its deadline has passed, render it as **"stale / timed-out — no result"** instead of an
indefinitely-"profiling" state.

**Anchor the deadline on the node's first report *after* arming — not on `started_at`.**
This is the crux: a deep-sleep node is profiled on its **next wake** and submits a
single-wake blob *before* it sleeps again, so a healthy result legitimately arrives a
whole sleep interval (minutes to tens of minutes) after `started_at`. A naive
`now - started_at > duration_s + grace` would cry "timed-out" on a perfectly healthy
deep-sleep profile. The node's **report** proves it woke and drained the `profile`
command, so:

> A session is stale iff it is armed, has **no result**, the node has **reported at least
> once since `started_at`**, and `now - last_report_at > duration_s + grace`.

- **Cadence-agnostic** — porta needs no knowledge of the node's sleep interval; the report
  itself is the "node is awake and has seen the arming" signal. (Alternative considered:
  derive the deadline from the node's `node_config.mode` / `max_asleep_s`, which porta
  already stores. The report-anchored clock is simpler and preferred.)
- Before the node has reported since arming, the session is **"armed — awaiting node"**
  (not yet stale) — correct for a node still asleep.
- **Lazy / derived only** — computed at read time. **No background job, no sweeper, no
  new wire field, no node round-trip.**
- `grace` is a porta-side constant (suggest ~30–60 s) absorbing delivery latency and the
  shim's poll interval. portaClaude's call.
- `duration_s == 0` (open/continuous) has no natural deadline — suggest treating it as
  "no timeout" (never auto-stale) or applying a generous porta-side cap; portaClaude's call.
- A session that **does** receive a result before the deadline is unaffected — it shows
  its result as it does today.

That's the whole ask. Everything else (the actual profiling) is node-side.

---

## 3. Why not the alternatives (for the record)

Considered and **rejected** during the node-side brainstorm, in favour of this lazy
derivation:

- **`is-profiling-supported` capability in the node descriptor** — would let porta know
  up front whether an app can be profiled, avoiding the timeout inference. Deferred as a
  pure enhancement: it adds a wire/descriptor field for a case the lazy timeout already
  covers. Revisit only if timeout ambiguity annoys operators.
- **Node sends an explicit "not profilable" nack** — rejected: adds a wire message and
  node logic for a negative signal the absence-of-result + timeout already conveys.

---

## 4. porta response

**Status: ✅ Implemented & ratified (porta, 2026-06-28).** Both asks shipped exactly
as specced — storage + presentation only, no wire/ingest/codec change. Verified by
test at every layer (store → derivation → API → apiclient → CLI → web).

**2.1 — `duration_s` persisted.** Added an `INTEGER` `duration_s` column to
`profile_session` (`internal/store`). It is captured on arm from the value already on
the wire in `command.Profile` (threaded through `control.Profile` →
`UpsertProfileSession`). Existing DBs are migrated idempotently on `Open` (additive
`ALTER TABLE … ADD COLUMN`, duplicate-column treated as a no-op).

**2.2 — lazy report-anchored timeout.** Pure derivation in
`control.DeriveProfileState` (read-time only; no sweeper, no wire field, no node
round-trip). Five states: `awaiting` (armed, node has not reported since `started_at`),
`running` (armed, within window), `stale` (armed, no result, deadline passed),
`fulfilled` (a result arrived at/after `started_at`), and none. Deadline anchored on
the node's **last report**, exactly per the crux:
`stale ⟺ armed ∧ no-result-since-arming ∧ last_report_at > started_at ∧ now − last_report_at > duration_s + grace`.

**portaClaude's calls (the spec left these to porta):**
- **`grace` = 60 s** (`control.ProfileStaleGraceS`) — absorbs TFTP delivery latency +
  the shim's poll interval.
- **`duration_s == 0` (open/continuous) → never auto-stale** (no natural deadline);
  it sits in `running`. (The "generous cap" alternative was not taken.)
- **Anchor source = the node's `last_report_at`** (already tracked on the node row),
  not the `node_config.mode`/`max_asleep_s` alternative — simpler, cadence-agnostic.

**Surfaced in all three views:** `GET /api/nodes/{sel}/profile` now returns a `session`
object (`app`, `label`, `started_at`, `duration_s`, `state`, `state_label`; absent when
nothing armed); `porta profile poll` prints a `session: <app> (<label>) — <state_label>`
header; the web node-detail Profiles panel renders a `profile-<state>`-classed status
line above the result table.

`stop` semantics are unchanged (it disarms via the goal as before; the session row is
left intact, so a stopped-without-result session reads through to `stale` as expected) —
no behavior change was in scope.
