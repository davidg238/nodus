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
    // Reached only if block.call did NOT throw: encode + submit the completed wake.
    blob := Profiler.encode app PROFILE-CUTOFF
    submit-result_ app blob
    return result
  finally:
    Profiler.uninstall

/** Submits $blob for $app to the supervisor's ProfileResultService. */
submit-result_ app/string blob/ByteArray -> none:
  results := ProfileResultServiceClient
  results.open
  try:
    results.submit app blob
  finally:
    results.close
