import expect show *
import ..jog show key-to-action

main:
  expect-equals "sp+"   (key-to-action 0x01)  // Up
  expect-equals "sp-"   (key-to-action 0x02)  // Down
  expect-equals "out-"  (key-to-action 0x03)  // Left
  expect-equals "out+"  (key-to-action 0x04)  // Right
  expect-equals "auto"  (key-to-action 0x05)  // Select
  expect-equals "none"  (key-to-action 0x06)  // L1 (unmapped)
