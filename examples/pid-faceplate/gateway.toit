// examples/pid-faceplate/gateway.toit — porta integration: edge-triggered config-down
// and telemetry-up. ConfigTracker is pure + host-tested; the task loops (telemetry-task,
// config-task) are added in Tasks 11/12 and use the nodus service clients.
import .loop show Loop

APP ::= "pid-faceplate"

// Tracks last-seen value per key; changed? is true only when a non-null value differs.
class ConfigTracker:
  seen_ /Map := {:}

  changed key/string value/any -> bool:
    if value == null: return false
    if seen_.contains key and seen_[key] == value: return false
    seen_[key] = value
    return true
