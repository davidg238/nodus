// Copyright (c) 2026 Ekorau LLC

// src/log_service.toit — the supervisor-side capture of the SDK LogService.
// Installing this at PRIORITY-PREFERRED-STRONGLY makes every container's `log.*`
// funnel here WITH its level/tags preserved (provide Log as well as Print, else
// log records degrade through StandardLogService_ -> print and lose structure).
// Tees to UART via the low-level print_ (no re-entry) and enqueues to a LogRing.
import system.services
import system.api.log show LogService LogServiceClient
import log.level show level-name
import .log_ring show LogRing

export LogServiceClient

class LogCaptureProvider extends services.ServiceProvider
    implements LogService services.ServiceHandler:
  ring_/LogRing
  constructor .ring_:
    super "porta/log-capture" --major=1 --minor=0
    provides LogService.SELECTOR --handler=this
        --priority=services.ServiceProvider.PRIORITY-PREFERRED-STRONGLY

  handle index/int arguments/any --gid/int --client/int -> any:
    if index == LogService.LOG-INDEX:
      return log arguments[0] arguments[1] arguments[2] arguments[3] arguments[4]
    unreachable

  /** Tees a formatted line to UART via print_ (no re-entry) and buffers the
      structured record (level + tags preserved). */
  log level/int message/string names/List? keys/List? values/List? -> none:
    print_ "$(level-name level): $message"
    tag-map/Map? := null
    if keys and values and keys.size == values.size and keys.size > 0:
      tag-map = {:}
      keys.size.repeat: | i | tag-map[keys[i]] = values[i]
    ring_.add {"ts": Time.now.ns-since-epoch, "level": level, "message": message, "tags": tag-map}
