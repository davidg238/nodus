// examples/wedge/wedge.toit — WATCHDOG wedge payload, run-loop. Exercises the
// supervisor's WatchdogService restart path (the run-loop analog of examples/oom for
// the panic path): registers a short liveness deadline, then deliberately goes silent
// (never checks in), simulating a payload whose reader task has died but whose process
// is still up. The supervisor's sweep-watchdog detects the missed checkin and restarts
// the container — at most the registry's restart cap (default 3) times, after which it
// is abandoned.
//
// Each (re)start logs a boot banner; with console forwarding on
// (`porta device set-console --on`) those banners ship as telemetry, so the restart
// cadence is observable from the gateway. The crisp "payload wedge missed its checkin
// — restarting" line is a supervisor serial print and is NOT forwarded — a known
// gateway blind spot (the gateway sees the effect, not the cause).
//
// Deploy:  nodus run examples/wedge/wedge.toit -d fwkb --lifecycle run-loop --trigger boot
import nodus.telemetry_service show TelemetryServiceClient
import nodus.watchdog_service show WatchdogServiceClient

CHECKIN-DEADLINE-MS ::= 15_000   // Well under the 60s loop sweep, so always overdue.

main:
  tel := TelemetryServiceClient
  tel.open
  tel.log "wedge: boot — registering watchdog (deadline $(CHECKIN-DEADLINE-MS)ms), then going silent"

  wd := WatchdogServiceClient
  wd.open
  // register returns false until the supervisor has tracked this container (startup or
  // post-restart race) — retry until it sticks, exactly like the vin payload.
  while not (wd.register CHECKIN-DEADLINE-MS): sleep --ms=100
  tel.log "wedge: registered — now wedged (never checking in); expecting a watchdog restart"

  // Stay alive but never check in: the process lives, the "reader" is dead. This is
  // precisely what the watchdog guards against — a payload that is up but stuck.
  while true:
    sleep --ms=1000
