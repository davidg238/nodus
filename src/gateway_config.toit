// Copyright (c) 2026 Ekorau LLC

// nodus/src/gateway_config.toit — resolves the provisioned gateway address from the
// nested `porta` firmware-config group into a validated GatewayConfig.
//
// Shape conforms to porta docs/specs/2026-06-02-tools-toit-design.md §7 and porta's
// devsdk/provision constants:
//   firmware.config["porta"] == { "gateway.host": "<host>", "gateway.port": <port> }

/** Firmware-config group holding the provisioned gateway address (mirrors "wifi"). */
KEY-GROUP ::= "porta"
/** Sub-key within the porta group: gateway host (string, required). */
KEY-HOST ::= "gateway.host"
/** Sub-key within the porta group: gateway port (int, optional). */
KEY-PORT ::= "gateway.port"
/** Default gateway port when the port sub-key is absent or not an int. */
DEFAULT-PORT ::= 6969

/** The resolved gateway address a node polls. */
class GatewayConfig:
  host/string
  port/int
  constructor .host .port:

/**
Resolves the nested `porta` firmware-config group into a $GatewayConfig, or null.

Returns null when $porta-cfg is absent / not a $Map, or its $KEY-HOST sub-key is
  missing, blank, or not a string (the node is then unprovisioned). The port falls back
  to $DEFAULT-PORT when the $KEY-PORT sub-key is absent or not an int.
*/
resolve-gateway-config porta-cfg/any -> GatewayConfig?:
  if porta-cfg is not Map: return null
  host := porta-cfg.get KEY-HOST
  if host is not string or host.is-empty: return null
  port-raw := porta-cfg.get KEY-PORT
  port := port-raw is int ? port-raw : DEFAULT-PORT
  return GatewayConfig host port
