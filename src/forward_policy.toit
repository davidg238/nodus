// src/forward_policy.toit — pure forwarding-policy logic for the set-forward verb.
// Resolves a set-forward args map into a canonical, NVS-storable policy and decides
// per-entry shipping eligibility. The supervisor owns persistence + the gate; this
// module is pure (level helpers, resolve, should-ship) plus thin NVS wrappers.
import log.level show WARN-LEVEL FATAL-LEVEL
import system.storage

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
