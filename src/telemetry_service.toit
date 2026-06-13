// Copyright (c) 2026 Ekorau LLC

// device/telemetry_service.toit — the device-wide telemetry API + the drain hub.
// Payload apps open a TelemetryServiceClient and call `report` for metrics; the
// provider (spawned by the supervisor) buffers them in the metric ring. The same
// provider owns the print + log rings (fed by the Print/Log capture providers)
// and `drain` returns a single flat, wire-mapped list of all three streams.
import system.services
import .telemetry_buffer show TelemetryBuffer
import .print_ring show PrintRing
import .log_ring show LogRing
import .telemetry_codec show wire-entries

interface TelemetryService:
  static SELECTOR ::= services.ServiceSelector
      --uuid="7c3a1e90-2b4d-4f8a-9c6e-5a1b2c3d4e5f"
      --major=1
      --minor=0

  /**
  Reports a scalar metric $value under $name. $value must be an int, float, bool, or string.

  With no $timestamp (the default) the metric is live and carries no time on the wire, so the
    gateway ingest-stamps it with the report instant. Pass an absolute $timestamp (seconds
    since epoch) to record a true earlier event time — e.g. a deferred door close replayed on
    a later wake; that needs a credible real-time clock (the supervisor keeps one via NTP).
  */
  report name/string value --timestamp/int?=null -> none
  static REPORT-INDEX ::= 1

  /** Returns a flat, wire-mapped list of all buffered print/log/metric entries and empties the rings. */
  drain -> List
  static DRAIN-INDEX ::= 2

class TelemetryServiceClient extends services.ServiceClient implements TelemetryService:
  static SELECTOR ::= TelemetryService.SELECTOR
  constructor selector/services.ServiceSelector=SELECTOR:
    assert: selector.matches SELECTOR
    super selector

  report name/string value --timestamp/int?=null -> none: invoke_ TelemetryService.REPORT-INDEX [name, value, timestamp]
  drain -> List: return invoke_ TelemetryService.DRAIN-INDEX null

class TelemetryServiceProvider extends services.ServiceProvider
    implements TelemetryService services.ServiceHandler:
  metric_/TelemetryBuffer
  prints_/PrintRing
  logs_/LogRing
  constructor --metric/TelemetryBuffer --prints/PrintRing --logs/LogRing:
    metric_ = metric
    prints_ = prints
    logs_ = logs
    super "porta/telemetry" --major=1 --minor=0
    provides TelemetryService.SELECTOR --handler=this

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == TelemetryService.REPORT-INDEX:
      return report arguments[0] arguments[1] --timestamp=arguments[2]
    if index == TelemetryService.DRAIN-INDEX: return drain
    unreachable

  report name/string value --timestamp/int?=null -> none:
    entry := {"name": name, "value": value}
    if timestamp != null: entry["ts"] = timestamp   // Absent ⇒ live ⇒ gateway ingest-stamps.
    metric_.add entry

  drain -> List:
    return wire-entries --print=prints_.drain --log=logs_.drain --metric=metric_.drain
