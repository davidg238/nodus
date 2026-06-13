// Copyright (c) 2026 Ekorau LLC

// tests/log_ring_test.toit
import expect show *
import log.level show WARN-LEVEL ERROR-LEVEL FATAL-LEVEL INFO-LEVEL
import nodus.log_ring show LogRing

main:
  r := LogRing --cap=3
  r.add {"ts": 1, "level": INFO-LEVEL, "message": "a", "tags": null}
  r.add {"ts": 2, "level": WARN-LEVEL, "message": "b", "tags": {"k": "v"}}
  expect-equals 2 r.size
  out := r.drain
  expect-equals 2 out.size
  expect-equals "a" out[0]["message"]
  expect-equals "v" out[1]["tags"]["k"]
  expect-equals 0 r.size

  // Overflow (cap=3, 4 adds) evicts the oldest non-protected; prepends a WARN marker.
  4.repeat: | i | r.add {"ts": i, "level": INFO-LEVEL, "message": "$i", "tags": null}
  d := r.drain
  expect-equals 4 d.size                          // marker + 3 survivors
  expect-equals WARN-LEVEL d[0]["level"]
  expect-equals 1 d[0]["dropped"]                 // exactly one dropped
  expect-equals "1" d[1]["message"]               // oldest survivor

  // ERROR/FATAL are protected: an ERROR at the front survives a flood of INFO.
  p := LogRing --cap=3
  p.add {"ts": 1, "level": ERROR-LEVEL, "message": "boom", "tags": null}  // protected
  p.add {"ts": 2, "level": INFO-LEVEL, "message": "l1", "tags": null}
  p.add {"ts": 3, "level": INFO-LEVEL, "message": "l2", "tags": null}
  p.add {"ts": 4, "level": INFO-LEVEL, "message": "l3", "tags": null}     // evict oldest non-protected (l1)
  dp := p.drain
  expect-equals 4 dp.size                          // marker + boom + l2 + l3
  expect-equals 1 dp[0]["dropped"]
  expect-equals ERROR-LEVEL dp[1]["level"]
  expect-equals "boom" dp[1]["message"]
  expect-equals "l2" dp[2]["message"]

  // All-protected at capacity: incoming is dropped, protected entries stay.
  a := LogRing --cap=2
  a.add {"ts": 1, "level": FATAL-LEVEL, "message": "p1", "tags": null}
  a.add {"ts": 2, "level": ERROR-LEVEL, "message": "p2", "tags": null}
  a.add {"ts": 3, "level": INFO-LEVEL, "message": "late", "tags": null}   // no evictable → drop incoming
  da := a.drain
  expect-equals 3 da.size                          // marker + p1 + p2
  expect-equals 1 da[0]["dropped"]
  expect-equals "p1" da[1]["message"]
  expect-equals "p2" da[2]["message"]

  // Panic entries are FATAL and protected, drained verbatim.
  pa := LogRing --cap=2
  pa.add {"ts": 1, "level": FATAL-LEVEL, "message": "BASE64TRACE", "panic": true}
  pa.add {"ts": 2, "level": INFO-LEVEL, "message": "noise", "tags": null}
  pa.add {"ts": 3, "level": INFO-LEVEL, "message": "more", "tags": null}  // evict noise
  dpa := pa.drain
  expect-equals true dpa[1]["panic"]
  expect-equals "BASE64TRACE" dpa[1]["message"]

  expect-throw "INVALID_ARGUMENT": LogRing --cap=0
  print "log ring OK"
