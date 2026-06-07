# Northbound channels (b) — forwarding policy Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the single `console_forward` / `set-console` gate with a per-stream
forwarding policy (`set-forward` verb) that independently gates print / log (with a device-side
min-level) / telemetry, always delivers the FATAL-and-panic subset, and emits porta's ratified
enriched `data?id=` entries (`kind:"print"` + lowercase `level` on log lines).

**Architecture:** A new pure module `src/forward_policy.toit` owns three things: (1) resolving a
`set-forward` args map into a canonical, NVS-storable policy map (absolute semantics: an omitted
stream key ⇒ that stream off); (2) the eligibility predicate `should-ship entry policy -> bool`
over an enriched wire entry (FATAL/panic always eligible; log min-level filter); (3) thin NVS
load/save wrappers. The drain hub (`telemetry_service`) and codec (`telemetry_codec`) stay
**policy-agnostic** — `wire-entries` now emits the enriched shape but does no filtering. The
**supervisor** owns the gate: it resolves+persists the policy when a `set-forward` command drains,
and `flush-telemetry_` loads the policy and filters drained entries through `should-ship` before
shipping (early-returning before radio bring-up when nothing is eligible). Keeping the filter in
the supervisor (not the spawned provider) avoids the `spawn`-deep-copy stale-state hazard from
sub-spec (a).

**Tech Stack:** Toit (SDK v2.0.0-alpha.192). Host test suites under `tests/`. porta wire shape
ratified 2026-06-06 (see `docs/specs/porta-coordination-set-forward.md`): **hard cut** from
`set-console`; **stream-as-`kind`** (`kind:"print"` + optional lowercase `level` on log lines).

**Source spec:** `docs/specs/2026-06-06-northbound-channels-b-forwarding-design.md`
**porta coordination (ratified):** `docs/specs/porta-coordination-set-forward.md`

---

## Key shapes (locked — referenced across tasks)

**`set-forward` command args** (what `NodeCommand.decode` produces as `command.args`, verb stripped):
```json
{"print": {"on": false},
 "log": {"on": true, "level": "warn"},
 "telemetry": {"on": true}}
```
Per-stream objects may also carry `"every_s": <int>` (always-on cadence; Task 8 only).

**Canonical resolved policy map** (returned by `resolve-forward-policy`, stored in NVS under
`FORWARD-KEY`; `level` is an **int**, streams omitted from the command resolve to `{"on": false}`):
```
{"print":     {"on": <bool>, "every_s"?: <int>},
 "log":       {"on": <bool>, "level": <int 0..5>, "every_s"?: <int>},
 "telemetry": {"on": <bool>, "every_s"?: <int>}}
```

**Native ring drain entries** (unchanged from sub-spec a — the hub drains these):
- print ring: `{"ts": <int>, "text": <string>}`; dropped marker `{"ts":0,"text":"print: dropped N","dropped":N}`
- log ring: `{"ts":<int>,"level":<int>,"message":<string>,"tags":<any>}`; panic `{"ts":<int>,"level":5,"message":<base64>,"panic":true}`; dropped `{"ts":0,"level":3,"message":"log: dropped N","dropped":N}`
- metric ring: `{"ts":<int>,"name":<string>,"value":<scalar>}`; dropped `{"ts":0,"dropped":N}`

**Enriched wire entries** (what `wire-entries` now emits; what `should-ship` consumes; what ships
to porta as JSONL). `level` is a **lowercase string token**:
```json
{"kind": "print",  "text": "raw print line"}
{"kind": "log",    "level": "warn",  "text": "pump stalled"}
{"kind": "log",    "level": "fatal", "text": "out of memory"}
{"kind": "metric", "name": "pm25",   "value": 13.0}
{"kind": "panic",  "text": "<base64 trace blob>"}
```
- print-ring drops → `{"kind":"log","level":"warn","text":"print: dropped N"}`
- log-ring drops → `{"kind":"log","level":"warn","text":"log: dropped N"}`
- metric-ring drops → `{"kind":"log","level":"warn","text":"telemetry: dropped N"}`

**Level tokens** (index == SDK `log.level` int): `["trace","debug","info","warn","error","fatal"]`.
SDK `log.level.level-name` returns UPPERCASE (`"WARN"`) — **do not use it on the wire**; use the
lowercase `level-token` from Task 1 so it matches porta's `trace|debug|info|warn|error|fatal` vocab.

---

## File structure

- **Create** `src/forward_policy.toit` — pure policy: `level-token`, `parse-level`,
  `resolve-forward-policy`, `default-forward-policy`, `should-ship`, plus `FORWARD-KEY` +
  thin `load-forward-policy` / `save-forward-policy` NVS wrappers.
- **Create** `tests/forward_policy_test.toit` — host suite for the above.
- **Modify** `src/node_command.toit` — add `VERB-SET-FORWARD` / `is-set-forward`; remove
  `VERB-SET-CONSOLE` / `is-set-console`.
- **Modify** `src/telemetry_codec.toit` — `wire-entries` emits the enriched shape (no filtering).
- **Modify** `src/supervisor.toit` — drop `CONSOLE-KEY`; `set-forward` drain branch; rewire
  `flush-telemetry_` to take the bucket, filter via `should-ship`, and the two call sites.
- **Modify** `tests/telemetry_codec_test.toit` — enriched `wire-entries` expectations.
- **Modify** `tests/telemetry_service_test.toit` — enriched `drain` expectations.
- **Modify** `tests/node_command_test.toit` — add `set-forward` decode coverage.
- **Delete** `tests/set_console_apply_test.toit` (verb retired).
- **Modify** docs referencing `set-console`: `examples/wedge/wedge.toit:10`,
  `examples/vindriktning/vin.toit:6`, `examples/vindriktning/README.md:33`.

---

## Task 1: `forward_policy.toit` — level token helpers

**Files:**
- Create: `src/forward_policy.toit`
- Test: `tests/forward_policy_test.toit`

- [ ] **Step 1: Write the failing test**

Create `tests/forward_policy_test.toit`:
```toit
// tests/forward_policy_test.toit — pure forwarding-policy logic.
import expect show *
import nodus.forward_policy show level-token parse-level

main:
  // level-token: SDK int → lowercase porta vocab token (index == level int).
  expect-equals "trace" (level-token 0)
  expect-equals "warn"  (level-token 3)
  expect-equals "fatal" (level-token 5)

  // parse-level: lowercase token → int; unknown token → null (bad level rejected).
  expect-equals 3 (parse-level "warn")
  expect-equals 5 (parse-level "fatal")
  expect-equals 0 (parse-level "trace")
  expect-null (parse-level "shout")
  expect-null (parse-level "WARN")   // case-sensitive: porta vocab is lowercase

  print "forward_policy level helpers OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/forward_policy_test.toit`
Expected: FAIL — cannot find import `nodus.forward_policy` / undefined `level-token`.

- [ ] **Step 3: Write minimal implementation**

Create `src/forward_policy.toit`:
```toit
// src/forward_policy.toit — pure forwarding-policy logic for the set-forward verb.
// Resolves a set-forward args map into a canonical, NVS-storable policy and decides
// per-entry shipping eligibility. The supervisor owns persistence + the gate; this
// module is pure (level helpers, resolve, should-ship) plus thin NVS wrappers.

// Lowercase level tokens for the porta wire (index == SDK log.level int).
LEVEL-TOKENS_ ::= ["trace", "debug", "info", "warn", "error", "fatal"]

/** SDK log-level int → lowercase porta vocab token (e.g. 3 → "warn"). */
level-token level/int -> string: return LEVEL-TOKENS_[level]

/** Lowercase porta token → SDK log-level int, or null if $token is not a known level. */
parse-level token/string -> int?:
  idx := LEVEL-TOKENS_.index-of token
  return idx < 0 ? null : idx
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/forward_policy_test.toit`
Expected: PASS — prints `forward_policy level helpers OK`.

- [ ] **Step 5: Commit**

```bash
git add src/forward_policy.toit tests/forward_policy_test.toit
git commit -m "feat(nodus): forward_policy level token helpers (set-forward groundwork)"
```

---

## Task 2: `forward_policy.toit` — resolve + default policy

**Files:**
- Modify: `src/forward_policy.toit`
- Test: `tests/forward_policy_test.toit`

- [ ] **Step 1: Write the failing test**

Append to `main` in `tests/forward_policy_test.toit`, and extend the import:
```toit
// (extend the existing import line to:)
import nodus.forward_policy show level-token parse-level resolve-forward-policy default-forward-policy
```
```toit
  // default-forward-policy: every gate OFF, log min-level WARN (conservative default).
  d := default-forward-policy
  expect-equals false d["print"]["on"]
  expect-equals false d["log"]["on"]
  expect-equals 3 d["log"]["level"]
  expect-equals false d["telemetry"]["on"]

  // resolve: absolute semantics — only the streams present in the args are on; an
  // omitted stream resolves to off.
  p := resolve-forward-policy {
    "print": {"on": false},
    "log": {"on": true, "level": "warn"},
    "telemetry": {"on": true},
  }
  expect-equals false p["print"]["on"]
  expect-equals true  p["log"]["on"]
  expect-equals 3     p["log"]["level"]        // "warn" → int 3
  expect-equals true  p["telemetry"]["on"]

  // Omitted stream key ⇒ that stream off (the command is the whole policy, not a patch).
  q := resolve-forward-policy {"telemetry": {"on": true}}
  expect-equals false q["print"]["on"]
  expect-equals false q["log"]["on"]
  expect-equals true  q["telemetry"]["on"]

  // log with no explicit level ⇒ keep default WARN; a bad level is rejected → keep WARN.
  r := resolve-forward-policy {"log": {"on": true}}
  expect-equals 3 r["log"]["level"]
  bad := resolve-forward-policy {"log": {"on": true, "level": "shout"}}
  expect-equals 3 bad["log"]["level"]

  // explicit level other than warn carries through.
  e := resolve-forward-policy {"log": {"on": true, "level": "error"}}
  expect-equals 4 e["log"]["level"]

  // every_s (always-on cadence) is preserved when present, omitted otherwise.
  c := resolve-forward-policy {"telemetry": {"on": true, "every_s": 300}}
  expect-equals 300 c["telemetry"]["every_s"]
  expect-not (c["print"].contains "every_s")
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/forward_policy_test.toit`
Expected: FAIL — undefined `resolve-forward-policy` / `default-forward-policy`.

- [ ] **Step 3: Write minimal implementation**

Append to `src/forward_policy.toit`:
```toit
import log.level show WARN-LEVEL

/** A fresh, all-off policy (the conservative default before any set-forward lands). */
default-forward-policy -> Map:
  return {
    "print":     {"on": false},
    "log":       {"on": false, "level": WARN-LEVEL},
    "telemetry": {"on": false},
  }

/**
Resolves a set-forward $args map (decoded command args, verb stripped) into a
  canonical policy map. Absolute semantics: a stream key absent from $args resolves
  to off. The log level token is mapped to an int (default WARN; a bad token is
  rejected and falls back to WARN). $level is stored as an int for cheap comparison.
*/
resolve-forward-policy args/Map -> Map:
  return {
    "print":     resolve-stream_ (args.get "print"),
    "log":       resolve-log_ (args.get "log"),
    "telemetry": resolve-stream_ (args.get "telemetry"),
  }

resolve-stream_ spec/any -> Map:
  if spec is not Map: return {"on": false}
  out := {"on": (spec.get "on") == true}
  every := spec.get "every_s"
  if every is int: out["every_s"] = every
  return out

resolve-log_ spec/any -> Map:
  if spec is not Map: return {"on": false, "level": WARN-LEVEL}
  out := {"on": (spec.get "on") == true, "level": WARN-LEVEL}
  token := spec.get "level"
  if token is string:
    parsed := parse-level token
    if parsed != null: out["level"] = parsed   // bad token rejected → keep WARN
  every := spec.get "every_s"
  if every is int: out["every_s"] = every
  return out
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/forward_policy_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/forward_policy.toit tests/forward_policy_test.toit
git commit -m "feat(nodus): resolve set-forward args into canonical policy (absolute, default-off)"
```

---

## Task 3: `forward_policy.toit` — `should-ship` eligibility

**Files:**
- Modify: `src/forward_policy.toit`
- Test: `tests/forward_policy_test.toit`

- [ ] **Step 1: Write the failing test**

Extend the import and append to `main`:
```toit
// (extend import to add:)  should-ship
```
```toit
  // should-ship: gate enriched wire entries against a policy.
  // Policy: print off, log on @ warn, telemetry on.
  pol := resolve-forward-policy {"log": {"on": true, "level": "warn"}, "telemetry": {"on": true}}

  // print gated off.
  expect-not (should-ship {"kind": "print", "text": "x"} pol)
  // metric ships (telemetry on).
  expect (should-ship {"kind": "metric", "name": "pm", "value": 1} pol)
  // panic ALWAYS ships (must-deliver subset), even with everything else considered.
  expect (should-ship {"kind": "panic", "text": "b64"} pol)

  // log min-level: warn/error ship, info is below threshold and is dropped.
  expect (should-ship {"kind": "log", "level": "warn", "text": "w"} pol)
  expect (should-ship {"kind": "log", "level": "error", "text": "e"} pol)
  expect-not (should-ship {"kind": "log", "level": "info", "text": "i"} pol)

  // FATAL log ships regardless of the log gate (must-deliver subset).
  logoff := resolve-forward-policy {"telemetry": {"on": true}}   // log omitted ⇒ off
  expect-not (should-ship {"kind": "log", "level": "warn", "text": "w"} logoff)
  expect (should-ship {"kind": "log", "level": "fatal", "text": "boom"} logoff)
  // panic still ships with log off.
  expect (should-ship {"kind": "panic", "text": "b64"} logoff)
  // metric still ships (telemetry on); print still off.
  expect (should-ship {"kind": "metric", "name": "m", "value": 2} logoff)

  // all-off default: only panic + fatal survive.
  off := default-forward-policy
  expect-not (should-ship {"kind": "metric", "name": "m", "value": 1} off)
  expect-not (should-ship {"kind": "print", "text": "p"} off)
  expect-not (should-ship {"kind": "log", "level": "error", "text": "e"} off)
  expect (should-ship {"kind": "log", "level": "fatal", "text": "f"} off)
  expect (should-ship {"kind": "panic", "text": "b64"} off)

  // a log line missing/!string level ships when log is on (e.g. dropped markers).
  ondefault := resolve-forward-policy {"log": {"on": true}}
  expect (should-ship {"kind": "log", "text": "log: dropped 2"} ondefault)
  expect-not (should-ship {"kind": "log", "text": "log: dropped 2"} off)   // log off

  print "forward_policy should-ship OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/forward_policy_test.toit`
Expected: FAIL — undefined `should-ship`.

- [ ] **Step 3: Write minimal implementation**

Append to `src/forward_policy.toit` (extend the `log.level` import to add `FATAL-LEVEL`):
```toit
// change the import line to:
import log.level show WARN-LEVEL FATAL-LEVEL
```
```toit
/**
Decides whether an enriched wire $entry (a Map with "kind" and, for logs, a lowercase
  "level" token) is eligible to ship under the resolved $policy.
  - "panic"  → always (must-deliver subset).
  - "print"  → policy print gate.
  - "metric" → policy telemetry gate.
  - "log"    → a FATAL log always ships; otherwise the log gate must be on and the
               level must meet the policy's min-level. A log line with no parseable
               level (e.g. a dropped-count marker) ships whenever the log gate is on.
  Unknown kinds do not ship.
*/
should-ship entry/Map policy/Map -> bool:
  kind := entry.get "kind"
  if kind == "panic": return true
  if kind == "print": return policy["print"]["on"]
  if kind == "metric": return policy["telemetry"]["on"]
  if kind == "log":
    token := entry.get "level"
    lvl/int? := token is string ? (parse-level token) : null
    if lvl != null and lvl >= FATAL-LEVEL: return true   // FATAL must-deliver
    log-pol := policy["log"]
    if not log-pol["on"]: return false
    if lvl == null: return true                           // unleveled line, log on
    return lvl >= log-pol["level"]
  return false
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/forward_policy_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/forward_policy.toit tests/forward_policy_test.toit
git commit -m "feat(nodus): should-ship per-stream eligibility (FATAL/panic must-deliver)"
```

---

## Task 4: `forward_policy.toit` — NVS persistence wrappers

**Files:**
- Modify: `src/forward_policy.toit`
- Test: `tests/forward_policy_test.toit`

- [ ] **Step 1: Write the failing test**

Extend the import and append to `main`:
```toit
// (extend import to add:)  FORWARD-KEY load-forward-policy save-forward-policy
// (add to the imports at the top of the test file:)
import system.storage
```
```toit
  // Persistence round-trip over a RAM bucket (deep-sleep-surviving NVS analogue).
  bucket := storage.Bucket.open --ram "porta/forward-test"
  bucket.remove FORWARD-KEY        // clean slate for a repeatable run

  // Absent ⇒ the conservative default (all off).
  loaded := load-forward-policy bucket
  expect-equals false loaded["telemetry"]["on"]

  // Save then load returns the persisted policy.
  save-forward-policy bucket (resolve-forward-policy {"telemetry": {"on": true}})
  back := load-forward-policy bucket
  expect-equals true back["telemetry"]["on"]
  expect-equals false back["print"]["on"]

  bucket.remove FORWARD-KEY
  print "forward_policy persistence OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/forward_policy_test.toit`
Expected: FAIL — undefined `FORWARD-KEY` / `load-forward-policy`.

- [ ] **Step 3: Write minimal implementation**

Append to `src/forward_policy.toit` (add `import system.storage` at the top):
```toit
// add near the top with the other imports:
import system.storage

/** NVS key (in the supervisor's bucket) holding the resolved forwarding policy. */
FORWARD-KEY ::= "forward_policy"

/** Loads the resolved policy from $bucket, or the conservative all-off default if none. */
load-forward-policy bucket/storage.Bucket -> Map:
  return bucket.get FORWARD-KEY --if-absent=: default-forward-policy

/** Persists the resolved $policy to $bucket. */
save-forward-policy bucket/storage.Bucket policy/Map -> none:
  bucket[FORWARD-KEY] = policy
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/forward_policy_test.toit`
Expected: PASS — prints `forward_policy persistence OK`.

- [ ] **Step 5: Commit**

```bash
git add src/forward_policy.toit tests/forward_policy_test.toit
git commit -m "feat(nodus): persist forwarding policy in NVS (replaces console_forward flag)"
```

---

## Task 5: `node_command.toit` — `set-forward` verb (drop `set-console`)

**Files:**
- Modify: `src/node_command.toit:9`, `:32` (verb + predicate)
- Modify: `tests/node_command_test.toit` (add decode coverage)
- Delete: `tests/set_console_apply_test.toit`

- [ ] **Step 1: Write the failing test**

Append to `main` in `tests/node_command_test.toit` (extend its import to add `is-set-forward` is
not needed — `is-set-forward` is a method; just use it):
```toit
  // set-forward decodes its nested per-stream policy objects; it is a no-op on the goal plane.
  fwd := NodeCommand.decode (json.encode {
    "verb": "set-forward",
    "print": {"on": false},
    "log": {"on": true, "level": "warn"},
    "telemetry": {"on": true},
  })
  expect fwd.is-set-forward
  expect-equals "set-forward" fwd.verb
  // nested objects survive decode (values may be maps).
  expect-equals true (fwd.args["log"]["on"])
  expect-equals "warn" (fwd.args["log"]["level"])
  expect-equals true (fwd.args["telemetry"]["on"])
  expect-not fwd.is-set-poll
  goal = {:}
  apply-to-goal goal fwd          // set-forward is a no-op on the goal plane
  expect goal.is-empty
```

Also delete the retired console test:
```bash
git rm tests/set_console_apply_test.toit
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/node_command_test.toit`
Expected: FAIL — undefined method `is-set-forward`.

- [ ] **Step 3: Write minimal implementation**

In `src/node_command.toit`, replace the `set-console` verb constant (line 9) and predicate
(line 32). Change:
```toit
VERB-SET-CONSOLE ::= "set-console"
```
to:
```toit
VERB-SET-FORWARD ::= "set-forward"
```
and change:
```toit
  is-set-console -> bool: return verb == VERB-SET-CONSOLE
```
to:
```toit
  is-set-forward -> bool: return verb == VERB-SET-FORWARD
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/node_command_test.toit`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add src/node_command.toit tests/node_command_test.toit tests/set_console_apply_test.toit
git commit -m "feat(nodus): set-forward verb replaces set-console in NodeCommand (hard cut)"
```

---

## Task 6: `telemetry_codec.toit` — enriched `wire-entries`

`telemetry_service_test` consumes `wire-entries` output via `provider.drain`, so it breaks the
moment `wire-entries` changes — its update belongs in THIS task (not Task 7) to keep every commit
green.

**Files:**
- Modify: `src/telemetry_codec.toit:24-37`
- Test: `tests/telemetry_codec_test.toit` (rewrite the `wire-entries` block)
- Test: `tests/telemetry_service_test.toit` (enriched `drain` expectations)

- [ ] **Step 1: Write the failing test**

In `tests/telemetry_codec_test.toit`, change the import to pull `level-token` from forward_policy
is **not** needed — the codec keeps emitting tokens itself. Replace the `wire-entries` block
(from `// wire-entries:` to end of file) with:
```toit
  // wire-entries: each ring's native entries map to the ENRICHED wire shape —
  // prints → kind:"print"; logs → kind:"log" + lowercase level; panics → kind:"panic";
  // metrics → kind:"metric"; dropped markers → kind:"log" level:"warn".
  print-in := [{"ts": 5, "text": "hello"}, {"ts": 0, "text": "print: dropped 2", "dropped": 2}]
  log-in := [
    {"ts": 6, "level": INFO-LEVEL, "message": "info-line", "tags": null},
    {"ts": 7, "level": FATAL-LEVEL, "message": "BASE64", "panic": true},
    {"ts": 0, "level": WARN-LEVEL, "message": "log: dropped 1", "dropped": 1},
  ]
  metric-in := [{"ts": 8, "name": "pm25", "value": 13.0}, {"ts": 0, "dropped": 3}]

  w := wire-entries --print=print-in --log=log-in --metric=metric-in
  expect-equals 7 w.size
  // print stream → kind:"print".
  expect-equals "print" w[0]["kind"]
  expect-equals "hello" w[0]["text"]
  expect-equals "log" w[1]["kind"]                      // print drop → log/warn line
  expect-equals "warn" w[1]["level"]
  expect (w[1]["text"].contains "dropped 2")
  // log stream → kind:"log" with a lowercase level token + raw message (NOT folded "INFO:").
  expect-equals "log" w[2]["kind"]
  expect-equals "info" w[2]["level"]
  expect-equals "info-line" w[2]["text"]
  // panic → kind:"panic" (no level; the must-deliver subset).
  expect-equals "panic" w[3]["kind"]
  expect-equals "BASE64" w[3]["text"]
  // log drop marker.
  expect-equals "log" w[4]["kind"]
  expect-equals "warn" w[4]["level"]
  expect (w[4]["text"].contains "dropped 1")
  // metric → kind:"metric".
  expect-equals "metric" w[5]["kind"]
  expect-equals "pm25" w[5]["name"]
  expect-equals 13.0 w[5]["value"]
  // metric drop → log/warn line.
  expect-equals "log" w[6]["kind"]
  expect-equals "warn" w[6]["level"]
  expect (w[6]["text"].contains "dropped 3")

  print "telemetry codec OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/telemetry_codec_test.toit`
Expected: FAIL — `w[0]["kind"]` is `"log"` not `"print"`; `w[2]` has no `"level"` key.

- [ ] **Step 3: Write minimal implementation**

In `src/telemetry_codec.toit`, change the import line:
```toit
import log.level show level-name
```
to:
```toit
import .forward_policy show level-token
```
Replace the `wire-entries` function body (lines 24-37) and its toitdoc:
```toit
/**
Maps the three rings' native drained entries to the enriched porta wire shapes
  (ratified 2026-06-06): prints become {"kind":"print","text":...}; leveled logs
  become {"kind":"log","level":<lowercase token>,"text":...}; panics become
  {"kind":"panic","text":<base64>}; metrics become {"kind":"metric","name":...,
  "value":...}. Dropped-count markers from any ring surface as
  {"kind":"log","level":"warn",...} lines. No policy is applied here — the
  supervisor filters the result through forward_policy.should-ship before shipping.
*/
wire-entries --print/List --log/List --metric/List -> List:
  out := []
  print.do: | e/Map |
    if e.get "dropped": out.add {"kind": "log", "level": "warn", "text": e["text"]}
    else: out.add {"kind": "print", "text": e["text"]}
  log.do: | e/Map |
    if e.get "panic": out.add {"kind": "panic", "text": e["message"]}
    else if e.get "dropped": out.add {"kind": "log", "level": "warn", "text": e["message"]}
    else: out.add {"kind": "log", "level": (level-token e["level"]), "text": e["message"]}
  metric.do: | e/Map |
    if e.get "dropped": out.add {"kind": "log", "level": "warn", "text": "telemetry: dropped $e["dropped"]"}
    else: out.add {"kind": "metric", "name": e["name"], "value": e["value"]}
  return out
```

- [ ] **Step 4: Run test to verify it passes**

Run: `toit tests/telemetry_codec_test.toit`
Expected: PASS — prints `telemetry codec OK`.

- [ ] **Step 5: Update the drain-hub test (it consumes `wire-entries`)**

In `tests/telemetry_service_test.toit`, replace lines 24-35 (the `out :=` block through the
int-metric check) so the enriched drain output is asserted:
```toit
  out := provider.drain
  // Order: prints, then logs, then metrics (per wire-entries), now enriched.
  expect-equals 4 out.size
  expect-equals "print" out[0]["kind"]
  expect-equals "captured-print" out[0]["text"]
  expect-equals "log" out[1]["kind"]
  expect-equals "error" out[1]["level"]            // level 4 → "error"
  expect-equals "captured-error" out[1]["text"]
  expect-equals "metric" out[2]["kind"]
  expect-equals 13.0 out[2]["value"]
  expect (out[2]["value"] is float)
  expect-equals 7 out[3]["value"]
  expect (out[3]["value"] is int)
```

Run: `toit tests/telemetry_service_test.toit`
Expected: PASS — prints `telemetry service OK`.

- [ ] **Step 6: Commit**

```bash
git add src/telemetry_codec.toit tests/telemetry_codec_test.toit tests/telemetry_service_test.toit
git commit -m "feat(nodus): emit enriched stream-tagged wire entries (kind:print + lowercase level)"
```

---

## Task 7: `supervisor.toit` — drain branch + `flush-telemetry_` gate

**Files:**
- Modify: `src/supervisor.toit` — imports (`:32` area), `CONSOLE-KEY` (`:81`), drain branch
  (`:210-213`), call sites (`:154`, `:344`), `flush-telemetry_` (`:490`)

This task is integration wiring with no host unit test of its own (the supervisor is not
host-runnable). Its automated coverage is a clean `toit analyze` plus the full suite staying green;
the end-to-end policy gate is exercised by Task 9.

- [ ] **Step 1: Apply the supervisor changes**

In `src/supervisor.toit`:

(a) Add the forward_policy import (after the `config_store` import, ~line 29):
```toit
import .forward_policy show resolve-forward-policy load-forward-policy save-forward-policy should-ship
```

(b) Remove the `CONSOLE-KEY` constant (line 81):
```toit
CONSOLE-KEY ::= "console_forward"
```
Delete that line entirely.

(c) Replace the `set-console` drain branch (lines 210-213):
```toit
      else if command.is-set-console:
        on := command.args.get "on" --if-absent=: false
        bucket[CONSOLE-KEY] = on
        print "supervisor: console-forward now $on"
```
with:
```toit
      else if command.is-set-forward:
        policy := resolve-forward-policy command.args
        save-forward-policy bucket policy
        print "supervisor: forward policy updated"
```

(d) Replace the deep-sleep call site (line 154):
```toit
  // Ship telemetry produced this wake (after payloads ran), if forwarding is on.
  // This opens a second TFTP connection every wake the flag is on (not only poll wakes).
  if (bucket.get CONSOLE-KEY --if-absent=: false): flush-telemetry_ id gw
```
with:
```toit
  // Drain the rings and ship whatever the resolved forwarding policy makes eligible
  // (always the FATAL/panic must-deliver subset). flush-telemetry_ early-returns
  // before radio bring-up when nothing is eligible, so an all-off node stays dark.
  flush-telemetry_ bucket id gw
```

(e) Replace the always-on call site (line 344):
```toit
        if (bucket.get CONSOLE-KEY --if-absent=: false): flush-telemetry_ id gw
```
with:
```toit
        flush-telemetry_ bucket id gw
```

(f) Rewrite `flush-telemetry_` (lines 490-507) to take the bucket and filter:
```toit
flush-telemetry_ bucket/storage.Bucket id/string gw/GatewayConfig -> none:
  catch --trace:
    tclient := TelemetryServiceClient
    tclient.open
    entries := []
    try:
      entries = tclient.drain
    finally:
      tclient.close
    policy := load-forward-policy bucket
    shippable := entries.filter: should-ship it policy
    if shippable.is-empty: return
    body := build-data-body shippable
    gw-client := (WifiTransport --host=gw.host --port=gw.port).connect
    try:
      gw-client.put "data?id=$id" body
      print "supervisor: shipped $(shippable.size) telemetry entr(ies)"
    finally:
      gw-client.close
```
Update its toitdoc to note the policy filter (the rings are always drained; only the
policy-eligible entries ship, and the radio is brought up only when something is eligible).

- [ ] **Step 2: Analyze + confirm the suite stays green**

Run: `toit analyze src/supervisor.toit`
Expected: clean (no errors; pre-existing deprecation warnings, if any, unchanged). No references
to `CONSOLE-KEY`, `is-set-console`, or `console_forward` remain in `src/supervisor.toit`.

Run: `toit tests/telemetry_service_test.toit`
Expected: still PASS (unchanged since Task 6) — prints `telemetry service OK`.

- [ ] **Step 3: Commit**

```bash
git add src/supervisor.toit
git commit -m "feat(nodus): supervisor applies per-stream forward policy (retire console_forward gate)"
```

---

## Task 8: Always-on per-stream `every_s` cadence (cadence refinement)

Streams already coalesce with the report window when `every_s` is absent (Task 7). This task adds
the optional per-stream "due" coarsening for always-on nodes: a stream with `every_s` larger than
the report window ships only when its interval has elapsed. Deep-sleep ignores `every_s` entirely
(all enabled streams coalesce into the one radio session per wake — `flush-telemetry_` from Task 7
is unchanged for that path).

**Files:**
- Modify: `src/forward_policy.toit` — add the pure `stream-due` helper
- Modify: `src/supervisor.toit` — always-on loop tracks per-stream last-ship; gate the flush
- Test: `tests/forward_policy_test.toit`

- [ ] **Step 1: Write the failing test**

Extend the import to add `stream-due` and append to `main` in `tests/forward_policy_test.toit`:
```toit
  // stream-due: with no every_s the stream is always due (coalesce with the window).
  // With every_s set, it is due only once that many seconds have elapsed since last ship.
  expect (stream-due {"on": true} --now-us=10_000_000 --last-us=0)              // no every_s
  expect (stream-due {"on": true, "every_s": 300} --now-us=0 --last-us=0)        // never shipped (last 0)
  expect-not (stream-due {"on": true, "every_s": 300} --now-us=100_000_000 --last-us=1)   // 100s < 300s
  expect (stream-due {"on": true, "every_s": 300} --now-us=301_000_000 --last-us=1_000_000) // 300s elapsed
  print "forward_policy stream-due OK"
```

- [ ] **Step 2: Run test to verify it fails**

Run: `toit tests/forward_policy_test.toit`
Expected: FAIL — undefined `stream-due`.

- [ ] **Step 3: Write minimal implementation**

Append to `src/forward_policy.toit`:
```toit
/**
Whether an always-on stream is due to forward this window. A stream with no
  $every_s coalesces with the report window (always due). With $every_s set, it is
  due once that many seconds have elapsed since $last-us (a $last-us of 0 means
  "never shipped" → due). Deep-sleep does not call this; it coalesces every wake.
*/
stream-due stream/Map --now-us/int --last-us/int -> bool:
  every := stream.get "every_s"
  if every is not int: return true
  if last-us <= 0: return true
  return (now-us - last-us) >= (every * 1_000_000)
```

Then in `src/supervisor.toit`'s `run-always-on`, track a per-stream last-ship map and pass the
streams that are due into `flush-telemetry_`. Minimal wiring — add before the `while true` loop:
```toit
  last-ship := {"print": 0, "log": 0, "telemetry": 0}
```
and replace the always-on flush call site (the Task 7 `flush-telemetry_ bucket id gw` inside the
`with-timeout FLUSH-CAP` block) with a due-aware variant:
```toit
        now-us := clock-us
        policy := load-forward-policy bucket
        due := {:}
        ["print", "log", "telemetry"].do: | s |
          if stream-due policy[s] --now-us=now-us --last-us=last-ship[s]:
            due[s] = true
            last-ship[s] = now-us
        flush-telemetry_ bucket id gw --due=due
```
Extend `flush-telemetry_` (and its forward_policy import) to accept `--due/Map?=null`; when `due`
is non-null, additionally require `due` to contain the entry's stream before shipping (panic/FATAL
remain must-deliver regardless of `due`). Add a small private helper next to `flush-telemetry_`:
```toit
// stream-of-entry_ maps an enriched wire entry to its policy stream key, or null
// for the always-deliver subset (panic, and the metric/print streams map directly).
stream-of-entry_ entry/Map -> string?:
  kind := entry.get "kind"
  if kind == "metric": return "telemetry"
  if kind == "print": return "print"
  if kind == "log": return "log"
  return null   // panic → no stream gate
```
and in `flush-telemetry_`, change the filter to a single boolean-expression block (a stream is
shipped when it is policy-eligible AND — in always-on — either has no stream gate (panic) or is
due this window; deep-sleep passes `due==null` and applies no cadence gate):
```toit
    policy := load-forward-policy bucket
    shippable := entries.filter: | e |
      s := stream-of-entry_ e
      cadence-ok := (due == null) or (s == null) or (due.contains s)
      (should-ship e policy) and cadence-ok
```
Update the import in supervisor to add `stream-due` and the deep-sleep call site to pass no `--due`
(it already calls `flush-telemetry_ bucket id gw`, which defaults `due` to null).

> Note: this keeps deep-sleep behaviour identical to Task 7 (no cadence gate) and only coarsens
> always-on shipping. If porta never surfaces `every_s` on its CLI (coordination open-decision 5),
> the field is simply never set and every stream stays "always due" — Task 7 behaviour.

- [ ] **Step 4: Run the suite + analyze**

Run: `toit tests/forward_policy_test.toit`
Expected: PASS — prints `forward_policy stream-due OK`.

Run: `toit analyze src/supervisor.toit`
Expected: clean.

- [ ] **Step 5: Commit**

```bash
git add src/forward_policy.toit src/supervisor.toit tests/forward_policy_test.toit
git commit -m "feat(nodus): always-on per-stream every_s cadence (deep-sleep still coalesces)"
```

---

## Task 9: Drain-hub + policy integration — the codec↔policy contract end to end

Prove that entries produced by a **real drain hub** (`TelemetryServiceProvider.drain` →
`wire-entries`) are gated correctly by `should-ship`, and that the FATAL log + panic survive even
with the log/telemetry gates off. This is deliberately **in-process** (construct the rings + the
provider, seed the rings, call `.drain` directly) — it does NOT `spawn` and does NOT install the
provider as a service, so vanilla `print` for the status line is safe (the sub-spec a hang only
hits a process that routes `print`/`log` to a *cross-process* capture provider that never closes).
The added value over Task 3 is exercising the codec's real `wire-entries` output, not hand-built
entries.

**Files:**
- Create: `tests/forward_policy_drain_test.toit`

- [ ] **Step 1: Write the failing test**

Create `tests/forward_policy_drain_test.toit` that, in a single host process: builds the three
rings, seeds them directly (a print, an info log, a warn log, a fatal log, a synthesized panic, a
metric), constructs a `TelemetryServiceProvider`, drains it once, and asserts that filtering the
drained entries through `should-ship` with a representative policy yields exactly the expected
subset — and that the FATAL log + panic are present even when the log/telemetry gates are off.
```toit
// tests/forward_policy_drain_test.toit — policy gate over a real drain hub (in-process).
import expect show *
import nodus.telemetry_buffer show TelemetryBuffer
import nodus.print_ring show PrintRing
import nodus.log_ring show LogRing
import nodus.telemetry_service show TelemetryServiceProvider
import nodus.forward_policy show resolve-forward-policy default-forward-policy should-ship
import log.level show INFO-LEVEL WARN-LEVEL FATAL-LEVEL

main:
  metric := TelemetryBuffer --cap=64
  prints := PrintRing --cap=64
  logs := LogRing --cap=64
  provider := TelemetryServiceProvider --metric=metric --prints=prints --logs=logs

  prints.add {"ts": 1, "text": "a print"}
  logs.add {"ts": 2, "level": INFO-LEVEL,  "message": "an info",  "tags": null}
  logs.add {"ts": 3, "level": WARN-LEVEL,  "message": "a warn",   "tags": null}
  logs.add {"ts": 4, "level": FATAL-LEVEL, "message": "a fatal",  "tags": null}
  logs.add {"ts": 5, "level": FATAL-LEVEL, "message": "B64TRACE", "panic": true}
  provider.report "pm25" 13.0

  // Drain ONCE; the rings are now empty. should-ship is pure, so apply BOTH policies
  // to the same captured list rather than re-seeding/re-draining.
  entries := provider.drain      // enriched wire entries

  // Policy: log on @ warn, telemetry off, print off.
  pol := resolve-forward-policy {"log": {"on": true, "level": "warn"}}
  shipped := entries.filter: should-ship it pol
  kinds := shipped.map: it["kind"]
  // print dropped (off); info dropped (below warn); metric dropped (telemetry off);
  // warn + fatal logs + panic ship.
  expect-not (kinds.contains "print")
  expect-not (kinds.contains "metric")
  texts := shipped.map: it.get "text"
  expect (texts.contains "a warn")
  expect (texts.contains "a fatal")
  expect (texts.contains "B64TRACE")     // panic
  expect-not (texts.contains "an info")

  // All-off default policy: only the must-deliver subset (the fatal log + the panic) survives.
  off := default-forward-policy
  survivors := (entries.filter: should-ship it off).map: it["kind"]
  expect (survivors.contains "panic")
  // exactly one surviving "log" (the fatal); warn/info are gated off.
  fatal-logs := entries.filter: | e | (should-ship e off) and e["kind"] == "log"
  expect-equals 1 fatal-logs.size
  expect-equals "a fatal" fatal-logs[0]["text"]

  print "forward_policy drain OK"
```

- [ ] **Step 2: Run test to verify it fails / then passes**

Run: `timeout 60 toit tests/forward_policy_drain_test.toit; echo "exit=$?"`
Expected initially: FAIL if any assertion is wrong; iterate until PASS and the process exits
cleanly. Expected final: `forward_policy drain OK` then `exit=0`.

- [ ] **Step 3: Commit**

```bash
git add tests/forward_policy_drain_test.toit
git commit -m "test(nodus): drain-hub + policy integration (FATAL/panic must-deliver)"
```

---

## Task 10: Docs — retire `set-console` references in examples

**Files:**
- Modify: `examples/wedge/wedge.toit:10`
- Modify: `examples/vindriktning/vin.toit:6`
- Modify: `examples/vindriktning/README.md:33`

- [ ] **Step 1: Update the comments/README**

`examples/wedge/wedge.toit:10` — change:
```
// (`porta device set-console --on`) those banners ship as telemetry, so the restart
```
to:
```
// (`porta device set-forward --log on`) those banners ship as telemetry, so the restart
```

`examples/vindriktning/vin.toit:6` — change:
```
// on (`gateway device set-console --on`) for values to ship.
```
to:
```
// on (`porta device set-forward --telemetry on`) for values to ship.
```

`examples/vindriktning/README.md:33` — change:
```
porta device set-console -d <node> --on   # telemetry forwarding
```
to:
```
porta device set-forward -d <node> --telemetry on   # telemetry forwarding
```

- [ ] **Step 2: Verify no stale references remain in the package**

Run: `grep -rn "set-console\|CONSOLE-KEY\|is-set-console\|console_forward\|console-forward" src/ tests/ examples/`
Expected: no output (all references retired).

- [ ] **Step 3: Commit**

```bash
git add examples/wedge/wedge.toit examples/vindriktning/vin.toit examples/vindriktning/README.md
git commit -m "docs(nodus): point examples at set-forward (set-console retired)"
```

---

## Task 11: Final verification

- [ ] **Step 1: Run the full host suite**

Run:
```bash
for t in tests/*_test.toit; do echo "== $t"; timeout 120 toit "$t" || echo "FAIL $t"; done
```
Expected: every suite prints its `OK` line and none report `FAIL`. (Suite count is 22 today; this
adds `forward_policy_test` + `forward_policy_drain_test` and removes `set_console_apply_test`
→ 23.)

- [ ] **Step 2: Analyze the package**

Run: `toit analyze src/supervisor.toit src/forward_policy.toit src/telemetry_codec.toit src/node_command.toit`
Expected: clean (no errors; only pre-existing deprecation warnings unrelated to this change).

- [ ] **Step 3: Compile the examples (no regressions)**

Run:
```bash
for e in chatty wedge control-demo vindriktning; do echo "== $e"; toit analyze examples/$e/*.toit || echo "FAIL $e"; done
```
Expected: each analyzes clean (vindriktning includes vin.toit + the vendored driver).

- [ ] **Step 4: Confirm no stale gate references**

Run: `grep -rn "set-console\|CONSOLE-KEY\|is-set-console\|console_forward" src/ tests/ examples/`
Expected: no output.

- [ ] **Step 5: Final commit (if any verification fixups were needed)**

```bash
git add -A
git commit -m "chore(nodus): northbound-channels (b) verification fixups" || echo "nothing to fix up"
```

---

## Notes for the executor

- **Hardware reflash is out of scope for this plan.** (b) is a supervisor (firmware) change, so
  both HW nodes (fwkb, vin) need a reflash to honour it — but that happens in a later
  deploy/verify session alongside (c), per the milestone roadmap. This plan delivers green host
  suites + clean analysis only.
- **porta side is tracked separately** (ratified in `docs/specs/porta-coordination-set-forward.md`):
  `set-forward` verb/CLI, the enriched ingest (`kind:"print"` + `level`), and `monitor`
  rendering land on the porta repo. nodus's enriched entries are backward-compatible, so a node
  on (b) firmware ingests cleanly even against a not-yet-updated porta (it just loses the
  print/log/level distinction in rendering).
- **Do not pass the policy into the spawned provider.** The gate lives in the supervisor
  (`flush-telemetry_`), which owns the NVS bucket. This deliberately avoids the sub-spec (a)
  `spawn`-deep-copy hazard where a captured value goes stale across the process boundary.
- **`every_s` (Task 8) is a refinement, not the critical path.** Tasks 1–7 deliver a complete,
  shippable (b) for both power modes (deep-sleep fully gated; always-on coalesced with the report
  window). If time-boxing, Task 8 can land in a follow-up without leaving (b) half-built.
