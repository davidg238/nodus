// Copyright (c) 2026 Ekorau LLC

// src/profiling.toit — the app-side opt-in profiling shim. An app links one of these
// to cooperate with porta's profile verb (the supervisor cannot transparently profile
// another container's process; the Toit Profiler is per-process). Both entry points
// read the armed goal from ProfileControlService and submit the encoded result to
// ProfileResultService; they differ only in WHEN they read the goal and what they wrap:
//   profile-wake  — deep-sleep apps: check once at wake start, wrap the wake, submit
//                   before sleep.
//   profilable    — run-loop apps: a background task that polls the goal and profiles a
//                   bounded window whenever a fresh run is armed.
import .profile_service show ProfileControlServiceClient ProfileResultServiceClient

/** Profiler cutoff in per-mille (entries below this share are dropped). Matches the SDK default. */
PROFILE-CUTOFF ::= 10
/** Profile window used when an armed goal carries a non-positive duration_s. */
DEFAULT-PROFILE-S ::= 10
/** How often the run-loop watcher polls the profile goal. */
PROFILE-POLL-MS ::= 1000

/**
Deep-sleep apps: wraps a single wake's $block. Reads the profile goal for $app once; if
  armed, profiles $block end-to-end and submits the encoded result before returning. If
  disarmed, runs $block unprofiled. Returns $block's value either way.

duration_s is advisory here — a deep-sleep wake is naturally bounded by the app's own
  work, so the whole wake is profiled (the cap matters only for the run-loop watcher).
*/
profile-wake app/string [block] -> any:
  control := ProfileControlServiceClient
  control.open
  g/Map? := null
  try:
    g = control.goal app
  finally:
    control.close
  if g == null: return block.call

  Profiler.install true
  try:
    result/any := null
    try:
      Profiler.start
      result = block.call
    finally:
      Profiler.stop
    // Delivery is a side-channel: a failed encode/submit must not crash the app.
    catch --trace:
      blob := Profiler.encode app PROFILE-CUTOFF
      submit-result_ app blob
    return result
  finally:
    Profiler.uninstall

/**
Run-loop apps: spawns a background task that polls the profile goal for $app and, each
  time a fresh run is armed (a run_id it has not yet served), profiles for the commanded
  window (capped — DEFAULT-PROFILE-S when duration_s <= 0) and submits the encoded result.
  Returns immediately; the watcher lives for the app's lifetime. Idempotent per run_id, so
  a goal that stays armed is profiled once, not every poll.
*/
profilable app/string -> none:
  task::
    control := ProfileControlServiceClient
    control.open
    try:
      seen/int := -1
      while true:
        g/Map? := null
        // The control provider lives for the supervisor's lifetime; a throw here
        // means it's gone (teardown), so the watcher exits cleanly.
        exception := catch: g = control.goal app
        if exception != null: break
        if g != null and g["run_id"] != seen:
          seen = g["run_id"]
          // A transient encode/submit failure must not kill the watcher (that would
          // silently disable profiling for this app until reboot); log and keep polling.
          catch --trace:
            dur := g["duration_s"] > 0 ? g["duration_s"] : DEFAULT-PROFILE-S
            Profiler.install true
            try:
              Profiler.start
              sleep (Duration --s=dur)
              Profiler.stop
              blob := Profiler.encode app PROFILE-CUTOFF
              submit-result_ app blob
            finally:
              Profiler.uninstall
        sleep --ms=PROFILE-POLL-MS
    finally:
      // The provider may already be gone (teardown), so closing can throw too — that is
      // the normal exit path, not a fault.
      catch: control.close

/** Submits $blob for $app to the supervisor's ProfileResultService. */
submit-result_ app/string blob/ByteArray -> none:
  results := ProfileResultServiceClient
  results.open
  try:
    results.submit app blob
  finally:
    results.close
