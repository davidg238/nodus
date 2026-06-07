// examples/door/debounce_test.toit
import expect show *
import .debounce show debounced-level

main:
  // Clean steady reading settles immediately.
  expect-equals 1 (debounced-level [1, 1, 1])
  expect-equals 0 (debounced-level [0, 0, 0])
  // Bounce then settle high.
  expect-equals 1 (debounced-level [0, 1, 0, 1, 1, 1])
  // Bounce then settle low.
  expect-equals 0 (debounced-level [1, 0, 1, 0, 0, 0])
  // Never stabilizes within the sequence -> null.
  expect-null (debounced-level [1, 0, 1, 0])
  // Tunable stability window.
  expect-equals 1 (debounced-level [0, 1, 1] --required-stable=2)
  expect-null (debounced-level [0, 1, 0] --required-stable=2)
  expect-throw "INVALID_ARGUMENT": debounced-level [1] --required-stable=0
  print "debounce OK"
