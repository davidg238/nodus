// Copyright (c) 2026 Ekorau LLC

// src/forward_policy.toit — pure forwarding-policy logic for the set-forward verb.
// Resolves a set-forward args map into a canonical, NVS-storable policy and decides
// per-entry shipping eligibility. The supervisor owns persistence + the gate; this
// module is pure (level helpers, resolve, should-ship) plus thin NVS wrappers.
import log.level show WARN-LEVEL FATAL-LEVEL
import system.storage

/** NVS key (in the supervisor's bucket) holding the resolved forwarding policy. */
FORWARD-KEY ::= "forward_policy"

// Lowercase level tokens for the porta wire (index == SDK log.level int).
LEVEL-TOKENS_ ::= ["trace", "debug", "info", "warn", "error", "fatal"]

/** SDK log-level int → lowercase porta vocab token (e.g. 3 → "warn"). */
level-token level/int -> string: return LEVEL-TOKENS_[level]

/** Lowercase porta token → SDK log-level int, or null if $token is not a known level. */
parse-level token/string -> int?:
  idx := LEVEL-TOKENS_.index-of token
  return idx < 0 ? null : idx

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
  rejected and falls back to WARN). The level is stored as an int for cheap comparison.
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
    if parsed != null: out["level"] = parsed   // Bad token rejected → keep WARN.
  every := spec.get "every_s"
  if every is int: out["every_s"] = every
  return out

/**
Decides whether an enriched wire $entry (a Map with "kind" and, for logs, a lowercase
  "level" token) is eligible to ship under the resolved $policy.
  Intended for the enriched (b)-format wire entries where logs carry a `"level"` token;
  (a)-format entries fold the level into the text and have no `"level"` key.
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
    if lvl != null and lvl >= FATAL-LEVEL: return true   // FATAL must-deliver.
    log-pol := policy["log"]
    if not log-pol["on"]: return false
    if lvl == null: return true                           // Unleveled line, log on.
    return lvl >= log-pol["level"]
  return false

/** Loads the resolved policy from $bucket, or the conservative all-off default if none. */
load-forward-policy bucket/storage.Bucket -> Map:
  return bucket.get FORWARD-KEY --if-absent=: default-forward-policy

/** Persists the resolved $policy to $bucket. */
save-forward-policy bucket/storage.Bucket policy/Map -> none:
  bucket[FORWARD-KEY] = policy

/**
Whether an always-on stream is due to forward this window. A stream with no
  "every_s" key coalesces with the report window (always due). With "every_s" set,
  it is due once that many seconds have elapsed since $last-us (a $last-us of 0 means
  "never shipped" → due). Deep-sleep does not call this; it coalesces every wake.
*/
stream-due stream/Map --now-us/int --last-us/int -> bool:
  every := stream.get "every_s"
  if every is not int: return true
  if last-us <= 0: return true
  return (now-us - last-us) >= (every * 1_000_000)
