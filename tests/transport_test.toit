// Copyright (c) 2026 Ekorau LLC

// tests/transport_test.toit — pure gateway-error classification (issue #16).
import expect show *
import nodus.transport show transient-gateway-error

main:
  // A with-timeout deadline firing (the core constant's value is "DEADLINE_EXCEEDED").
  expect (transient-gateway-error DEADLINE-EXCEEDED-ERROR)
  // The tftp package's block-retry exhaustion, thrown as a string; prefix-matched so
  // the block number and retry count don't matter.
  expect (transient-gateway-error "TFTP: timed out at block 1 after 12 retries")
  expect (transient-gateway-error "TFTP: timed out at block 0 after 3 retries")
  // Everything else stays unexpected and keeps the trace → kind:"panic" path.
  expect-not (transient-gateway-error "OUT_OF_MEMORY")
  expect-not (transient-gateway-error "TFTP: illegal operation")
  expect-not (transient-gateway-error null)
  expect-not (transient-gateway-error 42)
