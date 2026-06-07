// examples/door/door_logic_test.toit
import expect show *
import .door_logic show STATE-OPEN STATE-CLOSED level-to-state

main:
  // Normally-open reed (and the active-low GPIO0 button): level 0 = closed, 1 = open.
  expect-equals STATE-CLOSED (level-to-state 0 --reed-no=true)
  expect-equals STATE-OPEN   (level-to-state 1 --reed-no=true)
  // Normally-closed reed inverts.
  expect-equals STATE-OPEN   (level-to-state 0 --reed-no=false)
  expect-equals STATE-CLOSED (level-to-state 1 --reed-no=false)
  print "door_logic level-map OK"
