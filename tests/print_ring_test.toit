// Copyright (c) 2026 Ekorau LLC

// tests/print_ring_test.toit
import expect show *
import nodus.print_ring show PrintRing

main:
  r := PrintRing --cap=3
  r.add {"ts": 1, "text": "a"}
  r.add {"ts": 2, "text": "b"}
  expect-equals 2 r.size

  out := r.drain
  expect-equals 2 out.size
  expect-equals "a" out[0]["text"]
  expect-equals 0 r.size
  expect-equals 0 (r.drain).size                 // empty drain → nothing

  // Overflow evicts the oldest and prepends a dropped marker on drain.
  4.repeat: | i | r.add {"ts": i, "text": "$i"}  // cap=3 → "0" evicted
  d := r.drain
  expect-equals 4 d.size                          // 1 marker + 3 survivors
  expect-equals 1 d[0]["dropped"]
  expect (d[0]["text"].contains "dropped 1")
  expect-equals "1" d[1]["text"]                  // oldest survivor

  // cap < 1 rejected.
  expect-throw "INVALID_ARGUMENT": PrintRing --cap=0
  print "print ring OK"
