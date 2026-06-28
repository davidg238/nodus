// Copyright (c) 2026 Ekorau LLC

// tests/profiling_test.toit — the app-side opt-in profiling shim.
import expect show *
import nodus.profile_service show
    ProfileControlServiceClient ProfileControlServiceProvider
    ProfileResultServiceClient ProfileResultServiceProvider
import nodus.profiling show profile-wake

main:
  spawn::
    pc := ProfileControlServiceProvider
    pc.install
    pr := ProfileResultServiceProvider
    pr.install
    sleep (Duration --s=6)
    pc.uninstall
    pr.uninstall
  sleep --ms=200

  drainer := ProfileResultServiceClient
  drainer.open

  // Disarmed: the block runs, nothing is submitted.
  ran := false
  r1 := profile-wake "app": ran = true; 42
  expect ran
  expect-equals 42 r1
  expect-equals 0 drainer.drain.size

  // Armed: the block runs AND a non-empty blob is submitted for the app.
  arm := ProfileControlServiceClient
  arm.open
  arm.arm "app" --duration-s=10 --continuous=false --run-id=1
  arm.close
  ran2 := false
  r2 := profile-wake "app": (for i := 0; i < 50000; i++: ran2 = true); 99
  expect ran2
  expect-equals 99 r2
  out := drainer.drain
  expect-equals 1 out.size
  expect-equals "app" out[0]["app"]
  expect (out[0]["blob"].size > 0)

  // Throwing wake: the profiler is uninstalled and NO result is submitted for a wake
  // whose block threw — the exception propagates and leaves no leaked profiler state.
  arm2 := ProfileControlServiceClient
  arm2.open
  arm2.arm "app" --duration-s=10 --continuous=false --run-id=2
  arm2.close
  expect-throw "boom": profile-wake "app": throw "boom"
  expect-equals 0 drainer.drain.size

  // The profiler is usable again after the thrown wake (clean install/uninstall state):
  // a normal armed wake still profiles and submits exactly one non-empty blob.
  arm3 := ProfileControlServiceClient
  arm3.open
  arm3.arm "app" --duration-s=10 --continuous=false --run-id=3
  arm3.close
  ran3 := false
  r3 := profile-wake "app": (for i := 0; i < 50000; i++: ran3 = true); 7
  expect ran3
  expect-equals 7 r3
  out3 := drainer.drain
  expect-equals 1 out3.size
  expect-equals "app" out3[0]["app"]
  expect (out3[0]["blob"].size > 0)

  drainer.close
  print "profile-wake OK"
