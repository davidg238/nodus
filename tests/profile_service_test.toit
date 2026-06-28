// Copyright (c) 2026 Ekorau LLC

// tests/profile_service_test.toit — the profile control + result services.
import expect show *
import nodus.profile_service show
    ProfileControlServiceClient ProfileControlServiceProvider

main:
  spawn::
    provider := ProfileControlServiceProvider
    provider.install
    sleep (Duration --s=2)
    provider.uninstall
  sleep --ms=200  // let the provider register before we open a client.

  client := ProfileControlServiceClient
  client.open
  // Disarmed → null.
  expect-null (client.goal "app")
  // Arm → goal carries the commanded window + run_id.
  client.arm "app" --duration-s=15 --continuous=true --run-id=7
  g := client.goal "app"
  expect-equals "start" g["action"]
  expect-equals 15 g["duration_s"]
  expect-equals true g["continuous"]
  expect-equals 7 g["run_id"]
  // A different app is independent.
  expect-null (client.goal "other")
  // Disarm → back to null.
  client.disarm "app"
  expect-null (client.goal "app")
  client.close
  print "profile control service OK"
