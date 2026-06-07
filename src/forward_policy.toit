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
