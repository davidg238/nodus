// Copyright (c) 2026 Ekorau LLC

// device/watchdog_service.toit — the device-wide payload-liveness API. A run-loop
// payload opens a WatchdogServiceClient, calls `register` once and `checkin`
// periodically. The provider (installed by the supervisor in its MAIN process, so it
// can hold/restart Container handles) records liveness in a WatchdogRegistry keyed on
// the caller gid. The supervisor loop calls `expired`/`retrack`. A monitor.Mutex
// serializes the handler tasks against the loop task.
import monitor
import system.services
import .watchdog_registry show WatchdogRegistry

interface WatchdogService:
  static SELECTOR ::= services.ServiceSelector
      --uuid="b2f7c4a1-8e6d-4a3b-9f0c-1d2e3a4b5c6d"
      --major=1
      --minor=0
  /**
  Registers this payload's liveness $deadline-ms. Returns false if the supervisor has
    not yet tracked this payload's container (a startup/restart race) — the caller
    MUST retry until it returns true. Call once it succeeds, then $checkin periodically.
  */
  register deadline-ms/int -> bool
  static REGISTER-INDEX ::= 0

  /** Proves liveness; call more often than the registered deadline. */
  checkin -> none
  static CHECKIN-INDEX ::= 1

class WatchdogServiceClient extends services.ServiceClient implements WatchdogService:
  static SELECTOR ::= WatchdogService.SELECTOR
  constructor selector/services.ServiceSelector=SELECTOR:
    assert: selector.matches SELECTOR
    super selector

  register deadline-ms/int -> bool: return invoke_ WatchdogService.REGISTER-INDEX deadline-ms
  checkin -> none: invoke_ WatchdogService.CHECKIN-INDEX null

class WatchdogServiceProvider extends services.ServiceProvider
    implements services.ServiceHandler:
  registry_/WatchdogRegistry
  mutex_/monitor.Mutex ::= monitor.Mutex
  constructor --max-restarts/int=3:
    registry_ = WatchdogRegistry --max-restarts=max-restarts
    super "porta/watchdog" --major=1 --minor=0
    provides WatchdogService.SELECTOR --handler=this

  // The framework passes the calling container's gid; that is the payload identity.
  handle index/int arguments/any --gid/int --client/int -> any:
    if index == WatchdogService.REGISTER-INDEX:
      return arm gid arguments Time.monotonic-us
    if index == WatchdogService.CHECKIN-INDEX:
      checkin gid Time.monotonic-us
      return null
    unreachable

  // Synchronized registry surface (handler tasks + supervisor loop share the registry).
  track name/string gid/int -> none: mutex_.do: registry_.track name gid
  untrack name/string -> none: mutex_.do: registry_.untrack name
  arm gid/int deadline-ms/int now-us/int -> bool:
    result := mutex_.do: registry_.arm gid deadline-ms now-us
    return result
  checkin gid/int now-us/int -> bool:
    result := mutex_.do: registry_.checkin gid now-us
    return result
  expired now-us/int -> List:
    result := mutex_.do: registry_.expired now-us
    return result
  newly-abandoned now-us/int -> List:
    result := mutex_.do: registry_.newly-abandoned now-us
    return result
  retrack name/string new-gid/int -> none: mutex_.do: registry_.retrack name new-gid
  restart-count name/string -> int:
    result := mutex_.do: registry_.restart-count name
    return result
  max-restarts -> int: return registry_.max-restarts
