// Copyright (c) 2026 Ekorau LLC

// tests/profile_service_test.toit — the profile control + result services.
import expect show *
import nodus.profile_service show
    ProfileControlServiceClient ProfileControlServiceProvider
    ProfileResultServiceClient ProfileResultServiceProvider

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

  // --- result service: submit buffers, drain returns + empties ---
  spawn::
    rprovider := ProfileResultServiceProvider
    rprovider.install
    sleep (Duration --s=2)
    rprovider.uninstall
  sleep --ms=200

  rclient := ProfileResultServiceClient
  rclient.open
  expect-equals 0 rclient.drain.size            // nothing buffered yet
  rclient.submit "app" #[1, 2, 3]
  rclient.submit "app" #[4, 5]
  out := rclient.drain
  expect-equals 2 out.size
  expect-equals "app" out[0]["app"]
  expect-bytes-equal #[1, 2, 3] out[0]["blob"]
  expect-bytes-equal #[4, 5] out[1]["blob"]
  expect-equals 0 rclient.drain.size            // drain emptied the buffer
  rclient.close
  print "profile result service OK"
