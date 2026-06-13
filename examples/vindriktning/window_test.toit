// Copyright (c) 2026 Ekorau LLC

import expect show *
import .window show Window

main:
  w := Window 3
  expect-equals 0 w.size
  w.add 10; w.add 20
  expect-equals 2 w.size
  expect-equals [10, 20] w.values
  w.add 30; w.add 40            // over cap: oldest (10) drops
  expect-equals 3 w.size
  expect-equals [20, 30, 40] w.values
