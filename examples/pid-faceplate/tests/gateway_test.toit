import expect show *
import ..gateway show ConfigTracker

main:
  t := ConfigTracker
  // First sight of a non-null value is a change.
  expect-equals true  (t.changed"kp" 2.0)
  // Same value again is NOT a change.
  expect-equals false (t.changed"kp" 2.0)
  // New value is a change.
  expect-equals true  (t.changed"kp" 3.0)
  // null (key absent at gateway) is never a change.
  expect-equals false (t.changed"ti" null)
  // Independent keys tracked separately.
  expect-equals true  (t.changed"ti" 5.0)
  expect-equals false (t.changed"ti" 5.0)
