// Copyright (c) 2026 Ekorau LLC

import expect show *
import nodus.gateway_config show GatewayConfig resolve-gateway-config DEFAULT-PORT

main:
  // valid host + int port
  gw := resolve-gateway-config {"gateway.host": "192.168.0.175", "gateway.port": 6969}
  expect-not-null gw
  expect-equals "192.168.0.175" gw.host
  expect-equals 6969 gw.port

  // valid host, no port -> DEFAULT-PORT
  gw2 := resolve-gateway-config {"gateway.host": "10.0.0.1"}
  expect-not-null gw2
  expect-equals "10.0.0.1" gw2.host
  expect-equals DEFAULT-PORT gw2.port

  // valid host + non-int port (string) -> DEFAULT-PORT
  gw3 := resolve-gateway-config {"gateway.host": "10.0.0.1", "gateway.port": "6969"}
  expect-not-null gw3
  expect-equals DEFAULT-PORT gw3.port

  // null group -> null
  expect-null (resolve-gateway-config null)
  // empty map (no host) -> null
  expect-null (resolve-gateway-config {:})
  // empty-string host -> null
  expect-null (resolve-gateway-config {"gateway.host": ""})
  // non-string host (int) -> null
  expect-null (resolve-gateway-config {"gateway.host": 123})
  // non-Map input (a string) -> null
  expect-null (resolve-gateway-config "porta")
