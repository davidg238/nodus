// Copyright (c) 2026 Ekorau LLC

// src/profile_service.toit — the profile control + result services, hosted by the
// supervisor in spawn-remoting_ (siblings of ControlService). ProfileControlService
// carries the armed profile goal: the supervisor command-drain writes it (arm/disarm
// as a client), the app reads it (goal as a client). The goal lives in this provider's
// heap, which dies on deep-sleep — so an armed deep-sleep node profiles exactly one
// wake and re-arms only on a fresh `profile start` command.
import system.services

interface ProfileControlService:
  static SELECTOR ::= services.ServiceSelector
      --uuid="6d31f335-0928-4558-9598-961c0d955789"
      --major=1
      --minor=0
  /** The armed goal for $app, or null when disarmed. */
  goal app/string -> Map?
  static GOAL-INDEX ::= 0
  /** Arms $app for one profile run (supervisor → provider). */
  arm app/string --duration-s/int --continuous/bool --run-id/int -> none
  static ARM-INDEX ::= 1
  /** Clears $app's armed goal (supervisor → provider). */
  disarm app/string -> none
  static DISARM-INDEX ::= 2

class ProfileControlServiceClient extends services.ServiceClient implements ProfileControlService:
  static SELECTOR ::= ProfileControlService.SELECTOR
  constructor selector/services.ServiceSelector=SELECTOR:
    assert: selector.matches SELECTOR
    super selector

  goal app/string -> Map?: return invoke_ ProfileControlService.GOAL-INDEX app
  arm app/string --duration-s/int --continuous/bool --run-id/int -> none:
    invoke_ ProfileControlService.ARM-INDEX [app, duration-s, continuous, run-id]
  disarm app/string -> none: invoke_ ProfileControlService.DISARM-INDEX app

class ProfileControlServiceProvider extends services.ServiceProvider
    implements ProfileControlService services.ServiceHandler:
  goals_/Map ::= {:}   // app -> {"action","duration_s","continuous","run_id"}
  constructor:
    super "porta/profile-control" --major=1 --minor=0
    provides ProfileControlService.SELECTOR --handler=this

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == ProfileControlService.GOAL-INDEX: return goal arguments
    if index == ProfileControlService.ARM-INDEX:
      return arm arguments[0] --duration-s=arguments[1] --continuous=arguments[2] --run-id=arguments[3]
    if index == ProfileControlService.DISARM-INDEX: return disarm arguments
    unreachable

  goal app/string -> Map?: return goals_.get app
  arm app/string --duration-s/int --continuous/bool --run-id/int -> none:
    goals_[app] = {"action": "start", "duration_s": duration-s, "continuous": continuous, "run_id": run-id}
  disarm app/string -> none: goals_.remove app
