// examples/door/queue_test.toit
import expect show *
import .queue show encode-queue decode-queue QUEUE-VERSION

main:
  // Round-trip a close record.
  rec := {"state": "closed", "event_ts": 12345}
  enc := encode-queue rec
  expect-equals QUEUE-VERSION enc["v"]
  dec := decode-queue enc
  expect-equals "closed" dec["state"]
  expect-equals 12345 dec["event_ts"]

  // Optional battery survives the round-trip.
  encb := encode-queue {"state": "closed", "event_ts": 1, "battery": 3.7}
  expect-equals 3.7 (decode-queue encb)["battery"]

  // Absent / garbage / wrong-version RAM decodes to null (validity discipline).
  expect-null (decode-queue null)
  expect-null (decode-queue 42)
  expect-null (decode-queue "garbage")
  expect-null (decode-queue {"event_ts": 1})                 // no version marker
  expect-null (decode-queue {"v": 999, "event_ts": 1})       // wrong version
  expect-null (decode-queue {"v": QUEUE-VERSION})            // version but no event_ts
  print "queue OK"
