// examples/pid-faceplate/gateway.toit — porta integration: edge-triggered config-down
// and telemetry-up. ConfigTracker is pure + host-tested; the task loops (telemetry-task,
// config-task) use the nodus service clients.
import nodus.control_service show ControlServiceClient
import nodus.telemetry_service show TelemetryServiceClient
import .loop show Loop

APP ::= "pid-faceplate"

// Tracks last-seen value per key; changed is true only when a non-null value differs.
class ConfigTracker:
  seen_ /Map := {:}

  changed key/string value/any -> bool:
    if value == null: return false
    if seen_.contains key and seen_[key] == value: return false
    seen_[key] = value
    return true

// Reports pv/sp/out (floats) + auto every period. Best-effort: a closed/absent
// service must not kill the loop. Requires `device set-console on` to forward.
telemetry-task loop/Loop --period-ms/int=5000 -> none:
  tel := TelemetryServiceClient
  tel.open
  while true:
    s := loop.snapshot
    catch --trace:
      tel.report "pv"   s.pv
      tel.report "sp"   s.sp
      tel.report "out"  s.out
      tel.report "auto" s.auto
    sleep --ms=period-ms

// Polls ControlService; applies kp/ti/sp ONLY when a value changes (edge-triggered),
// so the gateway never re-clobbers the operator between its own writes. kp and ti are
// applied together via set-tuning, so re-read both when either changes.
config-task loop/Loop --period-ms/int=5000 -> none:
  ctrl := ControlServiceClient
  ctrl.open
  tracker := ConfigTracker
  while true:
    kp := ctrl.get APP "kp"
    ti := ctrl.get APP "ti"
    sp := ctrl.get APP "sp"
    if (tracker.changed "kp" kp) or (tracker.changed "ti" ti):
      use-kp := kp != null ? kp.to-float : loop.snapshot.kp
      use-ti := ti != null ? ti.to-float : loop.snapshot.ti
      loop.set-tuning use-kp use-ti
    if tracker.changed "sp" sp:
      loop.set-sp sp.to-float
    sleep --ms=period-ms
