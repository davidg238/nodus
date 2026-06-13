// Copyright (c) 2026 Ekorau LLC

// nodus/src/node_config.toit — the node's owned configuration surface: canonical NVS
// keys, the awake-window resolver, atomic set-mode validate/apply, set-name apply,
// and the effective-config echo builder. All logic here is pure (takes plain values
// / a Bucket) so it is host-testable; the supervisor wires it in.
import system.storage
import .forward_policy show level-token

// --- Canonical NVS keys (the flash bucket the supervisor opens). ---
/** NVS key: the node's active power mode ("deep-sleep" or "always-on"). */
MODE-KEY ::= "mode"
/** NVS key: deep-sleep cadence = how long it sleeps, in seconds. */
MAX-ASLEEP-KEY ::= "max_asleep_s"   // deep-sleep cadence = sleep duration
/** NVS key: deep-sleep awake settle floor in seconds. */
MIN-AWAKE-KEY ::= "min_awake_s"
/** NVS key: deep-sleep awake ceiling in seconds. */
MAX-AWAKE-KEY ::= "max_awake_s"
/** NVS key: human-readable node name. */
NAME-KEY ::= "name"

/** Power mode value: node wakes, polls, then deep-sleeps. */
POWER-MODE-DEEP-SLEEP ::= "deep-sleep"
/** Power mode value: node stays awake and polls on a fixed interval. */
POWER-MODE-ALWAYS-ON  ::= "always-on"

/** Default awake settle floor (seconds) used when $MIN-AWAKE-KEY is unprovisioned. */
DEFAULT-MIN-AWAKE-S ::= 5
/** Default awake ceiling (seconds) used when $MAX-AWAKE-KEY is unprovisioned. */
DEFAULT-MAX-AWAKE-S ::= 20

/** NVS key: always-on loop sleep (seconds) — the control-plane check-in cadence. */
LOOP-SLEEP-KEY ::= "loop_sleep_s"
/** Default always-on loop sleep (seconds) when $LOOP-SLEEP-KEY is unprovisioned. */
DEFAULT-LOOP-SLEEP-S ::= 60
/** Upper bound on a settable always-on loop sleep (seconds); caps the HW-watchdog budget. */
MAX-LOOP-SLEEP-S ::= 600

/**
The HW-watchdog timeout (ms) for an always-on loop sleeping $loop-sleep-s seconds:
  the longest legitimate feed gap — a full loop sleep plus every per-step cap — plus
  margin. Pure so the supervisor's derived budget is host-testable.
*/
watchdog-budget-ms loop-sleep-s/int --link/int --poll/int --stop/int --flush/int --margin/int -> int:
  return (loop-sleep-s + link + poll + stop + flush + margin) * 1000

/** The resolved deep-sleep awake window: a $min-s settle floor and a $max-s cap. */
class AwakeWindow:
  min-s/int
  max-s/int
  constructor .min-s .max-s:

/**
Resolves the deep-sleep awake windows from optionally-absent NVS values.

$min-raw/$max-raw are the stored knobs (null when unprovisioned → today's
  defaults). The floor is clamped to never exceed the ceiling.
*/
resolve-awake-windows min-raw/int? max-raw/int? -> AwakeWindow:
  min-s := min-raw != null ? min-raw : DEFAULT-MIN-AWAKE-S
  max-s := max-raw != null ? max-raw : DEFAULT-MAX-AWAKE-S
  if min-s > max-s: min-s = max-s
  return AwakeWindow min-s max-s

/**
Validates a $args map for the atomic `set-mode` command. Returns null when the
  whole command is acceptable, else a human-readable rejection reason.

Atomic: a deep-sleep command is accepted only if every required field is present
  and valid, so the node never half-applies.
*/
validate-set-mode args/Map -> string?:
  mode := args.get "mode"
  if mode == POWER-MODE-ALWAYS-ON:
    loop-sleep := args.get "loop_sleep_s"
    if loop-sleep != null:
      if loop-sleep is not int or loop-sleep <= 0: return "loop_sleep_s must be a positive int"
      if loop-sleep > MAX-LOOP-SLEEP-S: return "loop_sleep_s must be <= $MAX-LOOP-SLEEP-S"
    return null
  if mode != POWER-MODE-DEEP-SLEEP: return "unknown mode: $mode"
  max-asleep := args.get "max_asleep_s"
  if max-asleep is not int or max-asleep <= 0: return "max_asleep_s must be a positive int"
  max-awake := args.get "max_awake_s"
  if max-awake is not int or max-awake <= 0: return "max_awake_s must be a positive int"
  min-awake := args.get "min_awake_s"
  if min-awake != null:
    if min-awake is not int or min-awake <= 0: return "min_awake_s must be a positive int"
    if min-awake > max-awake: return "min_awake_s must be <= max_awake_s"
  return null

/**
Applies a validated $args `set-mode` to $bucket (NVS).

Precondition: `validate-set-mode args == null`. A deep-sleep node's cadence is
  its max_asleep_s, stored canonically under $MAX-ASLEEP-KEY.
  Switching to always-on leaves any prior deep-sleep keys (`min_awake_s`/`max_awake_s`)
  in NVS; this is harmless because the supervisor branches solely on `mode`.
*/
apply-set-mode bucket/storage.Bucket args/Map -> none:
  mode := args["mode"]
  bucket[MODE-KEY] = mode
  if mode == POWER-MODE-DEEP-SLEEP:
    bucket[MAX-AWAKE-KEY] = args["max_awake_s"]
    bucket[MAX-ASLEEP-KEY] = args["max_asleep_s"]
    min-awake := args.get "min_awake_s"
    if min-awake != null: bucket[MIN-AWAKE-KEY] = min-awake
  else:
    // always-on: store loop_sleep_s when provided; absent leaves the stored value / default.
    loop-sleep := args.get "loop_sleep_s"
    if loop-sleep != null: bucket[LOOP-SLEEP-KEY] = loop-sleep

/** Applies a `set-name` $name to $bucket (NVS). */
apply-set-name bucket/storage.Bucket name/string -> none:
  bucket[NAME-KEY] = name

/**
Maps a resolved forward policy (with an int log level, see
  forward_policy.resolve-forward-policy) to its wire echo form: per-stream
  `{"on": bool}` plus a lowercase `level` token where the stream carries a min-level,
  and an `every_s` passthrough where set (issue #15).
*/
forward-echo_ policy/Map -> Map:
  out := {:}
  policy.do: | stream/string spec/Map |
    entry := {"on": spec["on"]}
    level := spec.get "level"
    if level != null: entry["level"] = level-token level
    every := spec.get "every_s"
    if every != null: entry["every_s"] = every
    out[stream] = entry
  return out

/**
Builds the effective-config echo block for the report.

Per-mode schema: a deep-sleep node echoes its awake windows and `max_asleep_s`;
  an always-on node echoes `loop_sleep_s`. $name is omitted when null (unnamed
  node). $cadence-s is the value to echo — a deep-sleep node's max_asleep_s (from
  NVS $MAX-ASLEEP-KEY) or an always-on node's loop_sleep_s (from NVS $LOOP-SLEEP-KEY,
  defaulting to $DEFAULT-LOOP-SLEEP-S). $forward is the resolved forwarding policy to
  echo (null omits the block); echoed in wire form so the gateway can display the
  gate's state, since a silently-off gate is otherwise invisible from porta (issue #15).
*/
build-node-config --mode/string --cadence-s/int --min-awake-s/int --max-awake-s/int --name/string? --forward/Map?=null -> Map:
  cfg/Map := ?
  if mode == POWER-MODE-ALWAYS-ON:
    cfg = {"mode": mode, "loop_sleep_s": cadence-s}
  else:
    cfg = {
      "mode": mode,
      "min_awake_s": min-awake-s,
      "max_awake_s": max-awake-s,
      "max_asleep_s": cadence-s,
    }
  if forward != null: cfg["forward"] = forward-echo_ forward
  if name != null: cfg["name"] = name
  return cfg
