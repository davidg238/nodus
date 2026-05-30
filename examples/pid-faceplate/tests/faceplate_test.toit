import expect show *
import ..faceplate show value-to-y bar-height

main:
  // value 0 -> bottom, 100 -> top, 50 -> middle.
  expect-equals 220 (value-to-y 0.0)
  expect-equals 20  (value-to-y 100.0)
  expect-equals 120 (value-to-y 50.0)
  // bar height grows with value: 0 -> 0px, 100 -> full span (200px).
  expect-equals 0   (bar-height 0.0)
  expect-equals 200 (bar-height 100.0)
  expect-equals 100 (bar-height 50.0)
  // out-of-range clamps.
  expect-equals 20  (value-to-y 150.0)
  expect-equals 220 (value-to-y -10.0)
