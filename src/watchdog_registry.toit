// Copyright (c) 2026 Ekorau LLC

// device/watchdog_registry.toit — pure liveness bookkeeping for managed run-loop
// payloads. No device dependencies: the clock is passed in (now-us) so the logic is
// host-testable. The WatchdogServiceProvider wraps this behind a mutex; the supervisor
// loop calls `expired`/`retrack`. Identity across the RPC boundary is the caller gid.

/** One managed payload's liveness state. */
class Entry:
  gid/int := 0                  // current container gid (the RPC caller identity)
  deadline-ms/int := 0          // max silence before a checkin is overdue
  last-checkin-us/int := 0
  armed/bool := false           // true once the payload has registered a deadline
  restart-count/int := 0
  abandoned-announced/bool := false  // true once the cap-reached event has been reported
  constructor initial-gid/int: gid = initial-gid

/**
Tracks managed run-loop payloads by name. A payload is watched only after it has
  armed (registered) a deadline; it is restarted at most $max-restarts_ times.
*/
class WatchdogRegistry:
  entries_/Map ::= {:}          // name/string -> Entry
  max-restarts_/int
  constructor --max-restarts/int=3: max-restarts_ = max-restarts

  /** The restart cap (a payload is restarted at most this many times). */
  max-restarts -> int: return max-restarts_

  /** Restarts performed for $name so far (0 if unknown). */
  restart-count name/string -> int:
    e := entries_.get name --if-absent=: return 0
    return e.restart-count

  /** Records that a managed container for $name started with caller id $gid. */
  track name/string gid/int -> none:
    entries_[name] = Entry gid

  /** Stops watching $name (its payload was removed). A no-op if $name is unknown. */
  untrack name/string -> none:
    entries_.remove name --if-absent=: null

  /** Registers $gid's checkin $deadline-ms and starts watching it. False if gid unknown. */
  arm gid/int deadline-ms/int now-us/int -> bool:
    e := find-by-gid_ gid
    if not e: return false
    e.deadline-ms = deadline-ms
    e.last-checkin-us = now-us
    e.armed = true
    return true

  /** Refreshes $gid's last-checkin time. False if gid unknown. */
  checkin gid/int now-us/int -> bool:
    e := find-by-gid_ gid
    if not e: return false
    e.last-checkin-us = now-us
    return true

  /** Names that are armed, overdue at $now-us, and still under the restart cap. */
  expired now-us/int -> List:
    result := []
    entries_.do: | name/string e/Entry |
      if e.armed and e.restart-count < max-restarts_:
        if (now-us - e.last-checkin-us) > (e.deadline-ms * 1000): result.add name
    return result

  /**
  Names that have exhausted their restart cap and are overdue again — the supervisor
    has given up restarting them. Each is returned exactly once (subsequent calls omit it)
    so the caller can announce the cap northbound without re-emitting every window.
  */
  newly-abandoned now-us/int -> List:
    result := []
    entries_.do: | name/string e/Entry |
      if e.armed and e.restart-count >= max-restarts_ and not e.abandoned-announced:
        if (now-us - e.last-checkin-us) > (e.deadline-ms * 1000):
          e.abandoned-announced = true
          result.add name
    return result

  /** After restarting $name: adopt $new-gid and disarm (await re-register), bumping the count. */
  retrack name/string new-gid/int -> none:
    e := entries_.get name --if-absent=: return
    e.gid = new-gid
    e.armed = false
    e.restart-count++

  find-by-gid_ gid/int -> Entry?:
    entries_.do: | _ e/Entry | if e.gid == gid: return e
    return null
