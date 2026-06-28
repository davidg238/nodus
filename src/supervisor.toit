// Copyright (c) 2026 Ekorau LLC

// device/supervisor.toit
import esp32
import gpio
import log
import net
import ntp
import uuid
import encoding.json
import system.firmware
import system.storage
import system.containers

import .goal_state show GoalState LIFECYCLE-RUN-ONCE
import .inventory show Inventory InstalledApp
import .node_command show NodeCommand apply-to-goal
import .node_config show *
import .node_id show mac-to-id
import .report show build-report
import .reset_category show reset-for-report
import .image_writer show ImageStreamWriter
import .flash_image show ContainerImageInstaller
import .transport show WifiTransport GatewayClient transient-gateway-error
import .schedule_store show ScheduleStore clock-us
import .telemetry_buffer show TelemetryBuffer
import .print_ring show PrintRing
import .log_ring show LogRing
import .print_service show PrintCaptureProvider
import .log_service show LogCaptureProvider
import .telemetry_service show TelemetryServiceClient TelemetryServiceProvider
import .trace_service show TraceServiceProvider
import .telemetry_codec show build-data-body
import .config_store show load-config save-config set-config
import .forward_policy show resolve-forward-policy load-forward-policy save-forward-policy should-ship stream-due
import .control_service show ControlServiceProvider
import .profile_service show
    ProfileControlServiceClient ProfileControlServiceProvider
    ProfileResultServiceProvider ProfileResultServiceClient
import .watchdog_service show WatchdogServiceProvider
import .gateway_config show GatewayConfig resolve-gateway-config KEY-GROUP
import .wake_arm show WakeArm resolve-wake-arm
import .clock_sync show needs-sync

/** Fallback deep-sleep cadence (seconds) before the node has been told otherwise. */
DEFAULT-MAX-ASLEEP-S ::= 30

/**
A commanded `reboot` powers down for this brief interval and wakes via a full reboot.
  The SDK exposes no plain software-reset primitive (only deep-sleep / firmware
  upgrade-rollback / the watchdog), so a `reboot` uses a short deep-sleep — long enough to
  flush the final serial line. This surfaces next boot as reset-reason DEEPSLEEP, so the
  node attributes the wake reset category "software" out-of-band via the one-shot
  $REBOOT-COMMANDED-KEY marker (it knows it commanded the reboot) — see poll-and-reconcile.
*/
REBOOT-DELAY ::= Duration --ms=250

/**
Per-step graceful caps inside the always-on loop (seconds).
  LINK-CAP-S is not used as a per-window timeout (Approach A holds net.open); it pads
  the watchdog budget for link bring-up time.
*/
LINK-CAP-S ::= 15
// LINK-CAP-S pads the watchdog budget for link bring-up; no per-window link cap is taken (Approach A holds net.open).
POLL-CAP-S ::= 30
FLUSH-CAP-S ::= 20
/** Cap on awaiting a wedged payload's stop before proceeding to restart it. */
STOP-CAP-S ::= 10
/** HW-watchdog margin beyond the worst-case feed gap (seconds). */
WD-MARGIN-S ::= 30
// The HW watchdog is fed once per loop iteration, so its timeout must exceed the longest
//   legitimate gap between feeds — a full loop sleep plus every per-step cap (including a
//   single payload stop) plus margin. The loop sleep is now the settable, NVS-stored
//   `loop_sleep_s` (Option A: read once at run-always-on start), so the budget is a runtime
//   value derived via $watchdog-budget-ms — never a magic number.
POLL-CAP ::= Duration --s=POLL-CAP-S
STOP-CAP ::= Duration --s=STOP-CAP-S
FLUSH-CAP ::= Duration --s=FLUSH-CAP-S

/** NVS bucket + keys for persistent node-local state. */
BUCKET-NAME ::= "porta"
INVENTORY-KEY ::= "inventory"
// One-shot marker for a gateway-commanded reboot. Written before the reboot deep-sleep,
// read+cleared on the next report so that wake is attributed reset="software" (see
// poll-and-reconcile). The SDK has no SW-reset primitive, so the marker is how the node
// distinguishes a commanded reboot from a duty-cycle deep-sleep wake.
REBOOT-COMMANDED-KEY ::= "reboot_commanded"

// Clock sync: a RAM bucket (survives deep-sleep, not power loss — fine, since a power loss
// resets the RTC to 1970 which forces a resync anyway) holds the last successful NTP sync so
// most wakes skip the round-trip. A jump beyond CLOCK-JUMP-WARN-S is logged at WARN.
CLOCK-BUCKET ::= "porta/clock"
CLOCK-LAST-SYNC-KEY ::= "last_sync_s"
CLOCK-JUMP-WARN-S ::= 60

/**
One supervisor wake: identify, poll the gateway if due (drain commands → apply →
  reconcile → fetch/remove → report), start the installed payloads, then deep-sleep
  for the node-local poll interval. Deep-sleep wakes via full reboot, so $main is
  linear and the reboot is the loop.
*/
main:
  print "supervisor: awake (cause=$esp32.wakeup-cause)"
  id := mac-to-id esp32.mac-address
  bucket := storage.Bucket.open --flash BUCKET-NAME
  inventory := load-inventory bucket
  max-asleep-s := bucket.get MAX-ASLEEP-KEY --if-absent=: DEFAULT-MAX-ASLEEP-S

  // Resolve the provisioned gateway address before any bring-up. Without it the node
  // cannot poll, so it just sleeps (strict, no compiled fallback) until provisioned.
  gw := read-gateway-config
  if gw == null:
    print "supervisor: gateway address not provisioned (firmware.config[\"$KEY-GROUP\"]) — bake it via build-envelope.sh / nodus flash; sleeping for $(max-asleep-s)s"
    esp32.deep-sleep (Duration --s=max-asleep-s)
    return

  store := ScheduleStore (storage.Bucket.open --ram "porta/schedule")
  now := clock-us

  // Bring up the telemetry provider before any payload app can emit.
  spawn-remoting_
  sleep --ms=200  // let the provider register before payloads open clients

  // Poll on cold boot (empty inventory) or once the poll interval has elapsed.
  cold := inventory.apps.is-empty
  poll-due := cold or (now - store.last-poll-us) >= (max-asleep-s * 1_000_000)
  if poll-due:
    // Never strand the node awake on a transient failure: degrade and still sleep. A
    // failed poll delivers no report, so there is no counter to thread here —
    // classification only stops the kind:"panic" blob (#16).
    poll-e := catch --trace=(: | ex _ | not transient-gateway-error ex):
      max-asleep-s = poll-and-reconcile bucket inventory id max-asleep-s store gw --cold=cold
      store.last-poll-us = now
    if poll-e != null and transient-gateway-error poll-e:
      log.warn "poll failed on gateway timeout" --tags={"err": "$poll-e"}

  power-mode := bucket.get MODE-KEY --if-absent=: POWER-MODE-DEEP-SLEEP
  if power-mode == POWER-MODE-ALWAYS-ON:
    run-always-on bucket inventory id max-asleep-s store gw
    return   // unreachable: the always-on loop never returns

  // --- deep-sleep mode (default, unchanged below) ---
  run-once-handles := start-installed inventory

  windows := resolve-awake-windows (bucket.get MIN-AWAKE-KEY --if-absent=: null) (bucket.get MAX-AWAKE-KEY --if-absent=: null)
  if run-once-handles.is-empty:
    // No run-once payloads to await: settle for the provisioned floor.
    print "supervisor: observing for $(windows.min-s)s"
    sleep (Duration --s=windows.min-s)
  else:
    print "supervisor: waiting on $(run-once-handles.size) run-once payload(s) (cap $(windows.max-s)s)"
    e := catch:
      with-timeout (Duration --s=windows.max-s):
        run-once-handles.do: | c/containers.Container | c.wait
    if e:
      print "supervisor: payload cap hit after $(windows.max-s)s ($e) — proceeding to sleep"
    else:
      print "supervisor: run-once payload(s) finished; proceeding to sleep"

  // Drain the rings and ship whatever the resolved forwarding policy makes eligible
  // (always the FATAL/panic must-deliver subset). flush-telemetry_ early-returns
  // before radio bring-up when nothing is eligible, so an all-off node stays dark.
  // Its transient-degraded bool return is ignored here: deep-sleep keeps no per-window
  // poll_timeouts counter (a failed wake delivers no report anyway).
  flush-telemetry_ bucket id gw
  flush-profile-results_ id gw

  // Arm the next wake from the settled post-observe pin levels (a door that closed during
  // the observe window must arm for OPEN, not the level read at wake).
  arm-wakeups inventory

  print "supervisor: deep-sleeping for $(max-asleep-s)s"
  esp32.deep-sleep (Duration --s=max-asleep-s)

/**
Reads the provisioned gateway address from the `porta` firmware-config group, or null
  when unprovisioned (group/host absent or blank) or the firmware service is unavailable
  (the read throws). On-device only: on host the read throws and this returns null.
*/
read-gateway-config -> GatewayConfig?:
  catch --trace:
    return resolve-gateway-config firmware.config[KEY-GROUP]
  return null

/** Loads the inventory from NVS, or an empty one if none/garbage. */
load-inventory bucket/storage.Bucket -> Inventory:
  tree := bucket.get INVENTORY-KEY --if-absent=: null
  if tree == null: return Inventory.empty
  inventory := Inventory.decode tree
  installed-ids := containers.images.map: it.id
  dropped := inventory.prune-missing installed-ids
  if not dropped.is-empty:
    dropped.do: | name/string | print "supervisor: dropping stale app $name (image gone)"
    save-inventory bucket inventory
  return inventory

save-inventory bucket/storage.Bucket inventory/Inventory -> none:
  bucket[INVENTORY-KEY] = inventory.encode

/**
Connects, drains the command queue applying each command to a goal seeded from the
  current inventory, reconciles (fetch new/changed images, remove dropped apps),
  reports observed state, and returns the (possibly updated) poll interval.
Passing `--cold` marks a cold boot (empty inventory); the node includes its effective-config
  echo (`node_config`) in the report on a cold boot or after a config-changing command
  (set-mode, set-name), and omits it on steady-state wakes.
*/
// $loop-sleep-s is the always-on cadence currently *in effect* (the value run-always-on read
//   at boot under Option A), passed so the config echo reports what the node is actually doing
//   rather than a freshly-stored loop_sleep_s that won't take effect until the next reboot.
//   null (the deep-sleep / cold-boot callers) → fall back to the stored value.
// $poll-timeouts is the always-on loop's cumulative transient-timeout count, echoed in the
//   report's health block; deep-sleep callers omit it (a failed poll never reports).
poll-and-reconcile bucket/storage.Bucket inventory/Inventory id/string max-asleep-s/int store/ScheduleStore gw/GatewayConfig --cold/bool --loop-sleep-s/int?=null --poll-timeouts/int=0 -> int:
  print "supervisor: polling $gw.host:$gw.port as id=$id"
  client/GatewayClient := (WifiTransport --host=gw.host --port=gw.port).connect
  try:
    // Link is up: keep the real-time clock credible BEFORE starting payloads, so a deferred
    // door close can stamp its true absolute event time. Cheap (skipped on most wakes).
    sync-clock_
    goal-map := inventory.to-goal-map
    reboot-requested := false
    config-changed := false
    // Drain: each "commands" RRQ returns the oldest undelivered command, or a
    // zero-byte body when the queue is exhausted.
    while true:
      bytes := client.fetch-bytes "commands?id=$id"
      if bytes.is-empty: break
      command := NodeCommand.decode bytes
      if command.is-reboot:
        // Imperative one-shot (the queue delivers each command exactly once, so it never
        // re-fires after the node returns). Deferred: apply after the report below.
        reboot-requested = true
        print "supervisor: reboot requested"
      else if command.is-set-mode:
        err := validate-set-mode command.args
        if err != null:
          print "supervisor: rejected set-mode ($err)"
        else:
          apply-set-mode bucket command.args
          max-asleep-s = bucket.get MAX-ASLEEP-KEY --if-absent=: max-asleep-s
          config-changed = true
          print "supervisor: mode set to $(command.args["mode"])"
      else if command.is-set-name:
        if command.name == null:
          print "supervisor: rejected set-name (missing name)"
        else:
          apply-set-name bucket command.name
          config-changed = true
          print "supervisor: name set to $(command.name)"
      else if command.is-set-forward:
        policy := resolve-forward-policy command.args
        save-forward-policy bucket policy
        config-changed = true  // Re-echo node_config so the gateway view flips this report (#15).
        print "supervisor: forward policy updated"
      else if command.is-set:
        config := load-config bucket
        set-config config command.app command.config-key command.config-value
        save-config bucket config
        print "supervisor: set $(command.app).$(command.config-key) = $(command.config-value)"
      else if command.is-run or command.is-stop:
        apply-to-goal goal-map command
        print "supervisor: applied $command.verb $(command.name)"
      else if command.is-profile:
        apply-profile command
        print "supervisor: profile $(command.action) $(command.name)"
      else:
        print "supervisor: ignored unknown verb $command.verb"

    goal := GoalState.parse (json.encode {"apps": goal-map})
    recon := inventory.reconcile goal
    recon.to-fetch.do: | app |
      print "supervisor: fetching $app.name ($app.size B, crc=$app.crc)"
      installer := ContainerImageInstaller
      writer := ImageStreamWriter installer --size=app.size --crc=app.crc
      client.fetch "payload?id=$id&name=$app.name&crc=$app.crc" --to-writer=writer
      image-id := writer.commit
      inventory.apps[app.name] = InstalledApp --name=app.name --id=image-id --size=app.size --crc=app.crc --triggers=app.triggers --runlevel=app.runlevel --lifecycle=app.lifecycle
      print "supervisor: installed $app.name -> $image-id"
    recon.to-remove.do: | a/InstalledApp |
      print "supervisor: removing $a.name"
      catch --trace: containers.uninstall a.id
      inventory.apps.remove a.name
    save-inventory bucket inventory

    // Report observed state before sleeping (audit + convergence).
    reset-code := esp32.reset-reason
    // A gateway-commanded reboot deep-sleeps to reboot (the SDK has no SW-reset primitive),
    // so it wakes as reset-reason DEEPSLEEP — indistinguishable from a duty-cycle wake. The
    // one-shot marker written before that deep-sleep lets the node attribute this first wake
    // as "software" (its own platform state mapped onto porta §3.1's neutral vocab; the raw
    // reset_code stays 8/deep-sleep, so reset and reset_code deliberately disagree).
    reboot-attributed := bucket.get REBOOT-COMMANDED-KEY --if-absent=: false
    reset := reset-for-report reset-code --reboot-commanded=reboot-attributed
    power-mode := bucket.get MODE-KEY --if-absent=: POWER-MODE-DEEP-SLEEP
    node-config/Map? := null
    // Re-echo on cold boot, on a config change, and on a commanded-reboot wake. The last is
    // how an apply-on-reboot knob (always-on loop_sleep_s, Option A) takes effect, so without
    // it the gateway's view would stay stale at the pre-reboot cadence until the next config
    // change. reboot-attributed is a one-shot (cleared after this report lands), so it forces
    // exactly one re-echo of the now-in-effect config.
    if cold or config-changed or reboot-attributed:
      windows := resolve-awake-windows (bucket.get MIN-AWAKE-KEY --if-absent=: null) (bucket.get MAX-AWAKE-KEY --if-absent=: null)
      cadence-s := power-mode == POWER-MODE-ALWAYS-ON
          ? (loop-sleep-s != null ? loop-sleep-s : (bucket.get LOOP-SLEEP-KEY --if-absent=: DEFAULT-LOOP-SLEEP-S))
          : max-asleep-s
      node-config = build-node-config
          --mode=power-mode
          --cadence-s=cadence-s
          --min-awake-s=windows.min-s
          --max-awake-s=windows.max-s
          --name=(bucket.get NAME-KEY --if-absent=: null)
          --forward=(load-forward-policy bucket)
    body := build-report inventory --config=(load-config bucket) --uptime-us=clock-us --wakes=store.wakes --reset=reset --reset-code=reset-code --poll-timeouts=poll-timeouts --node-config=node-config
    client.put "report?id=$id" body
    print "supervisor: reported $(inventory.apps.size) app(s)"
    // Clear the one-shot marker only after the report carrying "software" has landed, so a
    // failed PUT retries the attribution next wake rather than silently downgrading to
    // deep-sleep. Cleared here (not at the write site) keeps it a true once-only report.
    if reboot-attributed: bucket.remove REBOOT-COMMANDED-KEY
    if reboot-requested:
      // End of poll: the batch drained and the report landed, so reboot now. deep-sleep is
      // terminal (the chip power-cycles and re-enters main), so the finally below does not
      // run — the power-down releases the link. Persist the one-shot marker BEFORE the
      // deep-sleep so the next wake attributes itself "software". NB: the command was marked
      // delivered on fetch, so if the PUT above threw we never reach here and the reboot is
      // silently lost (no redelivery) — consistent with the no-ACK best-effort command model.
      bucket[REBOOT-COMMANDED-KEY] = true
      print "supervisor: rebooting (commanded by gateway)"
      esp32.deep-sleep REBOOT-DELAY
    return max-asleep-s
  finally:
    client.close

/**
Keeps the ESP32 real-time clock credible via NTP so absolute event timestamps mean something
  (the RTC starts at the 1970 epoch on a cold boot and drifts; see clock_sync). Called from the
  poll path with the link already up. Syncs only when $needs-sync says so — not credible
  (cold-boot) or older than the daily resync window — so most deep-sleep wakes pay no radio
  cost. The applied adjustment is logged (WARN when it is a real jump, INFO for routine drift).
  Best-effort: a failed NTP round-trip just leaves the clock as-is and the node carries on.
*/
sync-clock_ -> none:
  ram := storage.Bucket.open --ram CLOCK-BUCKET
  last/int? := ram.get CLOCK-LAST-SYNC-KEY --if-absent=: null
  if not (needs-sync Time.now.s-since-epoch last): return
  result := ntp.synchronize
  if result == null:
    log.warn "clock: ntp sync failed; clock left as-is"
    return
  esp32.adjust-real-time-clock result.adjustment
  ram[CLOCK-LAST-SYNC-KEY] = Time.now.s-since-epoch
  jump := result.adjustment.in-s
  if jump.abs >= CLOCK-JUMP-WARN-S: log.warn "clock: ntp jump $(jump)s -> $Time.now"
  else: log.info "clock: ntp synced ($(jump)s) -> $Time.now"

/**
Starts every installed app (deep-sleep cleared running state each wake) and returns
  the $containers.Container handles of the run-once apps, so the caller can `wait` on
  them. run-loop apps are started but their handles are not returned — the caller must
  not block on a container that never exits.
*/
start-installed inventory/Inventory -> List:
  handles := []
  inventory.apps.do: | name/string a/InstalledApp |
    container/containers.Container? := null
    e := catch --trace: container = containers.start a.id
    if e: print "supervisor: could not start $name ($a.id): $e"
    else:
      print "supervisor: started $name ($a.id, $a.lifecycle)"
      if a.lifecycle == LIFECYCLE-RUN-ONCE: handles.add container
  return handles

/**
Like $start-installed but for always-on mode: starts every installed app and returns
  a name → $containers.Container map of the run-loop apps, so the supervisor can track
  and restart them via the WatchdogService. Run-once apps are started and dropped.
*/
start-installed-managed inventory/Inventory -> Map:
  managed := {:}
  inventory.apps.do: | name/string a/InstalledApp |
    container/containers.Container? := null
    e := catch --trace: container = containers.start a.id
    if e: print "supervisor: could not start $name ($a.id): $e"
    else:
      print "supervisor: started $name ($a.id, $a.lifecycle, gid=$container.gid)"
      if a.lifecycle != LIFECYCLE-RUN-ONCE: managed[name] = container
  return managed

/**
Always-on supervisor: never deep-sleeps. Brings the link up once, starts payloads,
  installs the WatchdogService provider in THIS process (so it holds the Container
  handles to restart), then loops one supervised northbound window per loop_sleep_s.
  The HW watchdog is fed each iteration as the whole-process backstop; every blocking
  call is capped with with-timeout so a slow gateway degrades into the next window.

  Option A (writeable loop_sleep_s, step 1): the settable cadence is read from NVS once
  here at start and the watchdog budget is derived from it once; a set-mode change to
  loop_sleep_s therefore takes effect on the next reboot (commandable). The live-retune
  variant (re-read + re-init each loop) is a later firmware step, gated on confirming
  esp32.watchdog-init is safe to re-call mid-run.
*/
run-always-on bucket/storage.Bucket inventory/Inventory id/string max-asleep-s/int store/ScheduleStore gw/GatewayConfig -> none:
  loop-sleep-s := bucket.get LOOP-SLEEP-KEY --if-absent=: DEFAULT-LOOP-SLEEP-S
  wd-ms := watchdog-budget-ms loop-sleep-s --link=LINK-CAP-S --poll=POLL-CAP-S --stop=STOP-CAP-S --flush=FLUSH-CAP-S --margin=WD-MARGIN-S
  print "supervisor: ALWAYS-ON (loop_sleep_s=$(loop-sleep-s)s, wd timeout $(wd-ms)ms)"
  esp32.watchdog-init --ms=wd-ms
  // Persistent link (Approach A): hold one network reference for the loop's lifetime.
  // net is reference-counted, so WiFi stays associated across windows; the per-window
  // TFTPClient.open/close inside poll-and-reconcile then only adjusts the refcount —
  // it does NOT re-associate. The loop never returns, so this reference lives forever.
  network := net.open
  wd := WatchdogServiceProvider
  wd.install

  managed := start-installed-managed inventory
  arm-wakeups inventory
  managed.do: | name/string c/containers.Container | wd.track name c.gid

  last-ship := {"print": 0, "log": 0, "telemetry": 0}
  poll-timeouts := 0
  while true:
    esp32.watchdog-reset
    // Trace only unexpected errors; an expected gateway transient (outage / WiFi
    // stall) degrades into the next window as a WARN + poll_timeouts tick (#16).
    poll-e := catch --trace=(: | ex _ | not transient-gateway-error ex):
      with-timeout POLL-CAP:
        max-asleep-s = poll-and-reconcile bucket inventory id max-asleep-s store gw --cold=false --loop-sleep-s=loop-sleep-s --poll-timeouts=poll-timeouts
        store.last-poll-us = clock-us
    if poll-e != null and transient-gateway-error poll-e:
      poll-timeouts++
      log.warn "poll window timed out" --tags={"err": "$poll-e"}
    // Apply the reconcile's lifecycle deltas now (not at the next boot): hot-start newly
    // installed run-loop payloads and stop ones removed from inventory.
    reconcile-managed_ wd managed inventory
    sweep-watchdog wd managed inventory
    flush-transient := false
    flush-e := catch --trace=(: | ex _ | not transient-gateway-error ex):
      with-timeout FLUSH-CAP:
        now-us := clock-us
        policy := load-forward-policy bucket
        due := {:}
        // last-ship is the cadence TICK, not a ship receipt: it advances whenever a
        // stream is due (its every_s window elapsed), independent of whether anything
        // of that stream actually drained/shipped. should-ship still gates on/off and
        // min-level separately, so an off stream never ships regardless of the tick.
        ["print", "log", "telemetry"].do: | s/string |
          if stream-due policy[s] --now-us=now-us --last-us=last-ship[s]:
            due[s] = true
            last-ship[s] = now-us
        flush-transient = flush-telemetry_ bucket id gw --due=due
        flush-profile-results_ id gw
    // Count once: a TFTP transient inside the flush surfaces via flush-transient (flush
    // already WARNed); an expired FLUSH-CAP re-throws out of flush's internal catch and
    // surfaces as flush-e — never both.
    if flush-e != null and transient-gateway-error flush-e:
      poll-timeouts++
      log.warn "flush window timed out" --tags={"err": "$flush-e"}
    else if flush-transient:
      poll-timeouts++
    sleep (Duration --s=loop-sleep-s)

/**
Converges the running run-loop ("managed") payloads with the inventory after a reconcile,
  so a runtime `container install --lifecycle run-loop` (or removal) takes effect this
  window instead of at the next supervisor boot — closing the always-on reboot-to-apply
  gap. Stops + untracks payloads removed from the inventory, then hot-starts + tracks
  installed run-loop payloads not yet running, and hot-swaps payloads whose installed image
  changed (an in-place update). Each container op is bounded/best-effort (a stuck stop or a
  failed start neither stalls the loop nor blocks the others), and the HW watchdog is fed
  per op so a batch of changes can't starve the chip.

  In-place image *updates* (a tracked payload whose installed image id changed because a
  reconcile fetched a new CRC) are hot-swapped in place: the stale container is stopped, the
  new image started + re-tracked with a fresh watchdog budget, then the superseded image is
  uninstalled to reclaim flash — no reboot, no leak. Closes the install/remove gap (#5) and
  the in-place-update follow-up.
*/
reconcile-managed_ wd/WatchdogServiceProvider managed/Map inventory/Inventory -> none:
  // Deliberately not wrapped in with-timeout: there is no unbounded blocking call here
  // (containers.start does not block on the payload; c.stop is capped at STOP-CAP), and a
  // single outer cap would wrongly bound a whole batch of start/stop ops. Each op feeds
  // the HW watchdog instead.
  running := {}                                  // Set of currently-running managed names.
  managed.keys.do: running.add it
  (inventory.managed-to-stop running).do: | name/string |
    esp32.watchdog-reset
    print "supervisor: stopping $name (removed from inventory)"
    c/containers.Container? := managed.get name
    if c: catch --trace: with-timeout STOP-CAP: c.stop
    managed.remove name
    wd.untrack name
  (inventory.managed-to-start running).do: | a/InstalledApp |
    esp32.watchdog-reset
    container/containers.Container? := null
    e := catch --trace: container = containers.start a.id
    if e: print "supervisor: could not hot-start $a.name ($a.id): $e"
    else:
      print "supervisor: hot-started $a.name ($a.id, $a.lifecycle, gid=$container.gid)"
      managed[a.name] = container
      wd.track a.name container.gid
  // In-place image updates: a tracked payload whose installed image id changed. Stop the
  // stale container, start the new image (re-track with a fresh budget — a deliberate swap
  // is not a fault, so it must not consume the restart cap), then uninstall the old image to
  // reclaim flash. Each op feeds the watchdog. Order is stop → start → uninstall: the old
  // image can only be uninstalled once its container is stopped, and it is reclaimed only
  // after the new one is confirmed running so a failed start never strands the payload
  // imageless (the next window re-detects the unchanged running id and retries).
  running-ids := {:}
  managed.do: | name/string c/containers.Container | running-ids[name] = c.id
  (inventory.managed-to-update running-ids).do: | a/InstalledApp |
    esp32.watchdog-reset
    old/containers.Container? := managed.get a.name
    old-id/uuid.Uuid? := old ? old.id : null
    fresh/containers.Container? := null
    e := catch --trace:
      if old: with-timeout STOP-CAP: old.stop
      fresh = containers.start a.id
    if e or fresh == null:
      print "supervisor: could not hot-swap $a.name ($old-id -> $a.id): $e"
    else:
      print "supervisor: hot-swapped $a.name ($old-id -> $a.id, gid=$fresh.gid)"
      managed[a.name] = fresh
      wd.track a.name fresh.gid
      // Reclaim the superseded image, best-effort. Never the new id (old-id != a.id holds
      // by construction — managed-to-update only returns changed ids — but guard anyway).
      if old-id and old-id != a.id:
        catch --trace: containers.uninstall old-id

/**
Restarts every managed payload whose checkin is overdue: stop the old container, start
  a fresh one from the same image, adopt its new gid. The stop is bounded and
  best-effort — a wedged payload that won't terminate promptly, or one that already
  exited (throws CLOSED), must neither stall the loop nor abort the restart below.
  Bounded by the registry's restart cap (after which `expired` stops returning it).
*/
sweep-watchdog wd/WatchdogServiceProvider managed/Map inventory/Inventory -> none:
  now := Time.monotonic-us
  (wd.expired now).do: | name/string |
    esp32.watchdog-reset    // re-feed per restart so N wedged payloads can't starve the chip
    restarted := false
    catch --trace:
      old/containers.Container? := managed.get name
      if old: catch: with-timeout STOP-CAP: old.stop
      a/InstalledApp? := inventory.apps.get name
      if a:
        fresh := containers.start a.id
        managed[name] = fresh
        wd.retrack name fresh.gid
        restarted = true
        // Forward the restart cause northbound, not just the payload's reboot effect.
        log-watchdog-event_ "watchdog: $name missed checkin — restart $(wd.restart-count name)/$(wd.max-restarts) (gid=$fresh.gid)"
    // A missed checkin whose restart did not complete (image gone, or start threw) must
    // still surface northbound — otherwise the cause is buried in a serial-only trace.
    if not restarted:
      log-watchdog-event_ --level=log.ERROR-LEVEL "watchdog: $name missed checkin — restart failed (image missing or won't start)"
  // A payload that exhausted its cap and is still overdue is abandoned — announce it
  // once so northbound silence reads as "given up", not "healthy & quiet" or "offline".
  (wd.newly-abandoned now).do: | name/string |
    esp32.watchdog-reset    // bound the feed gap if several payloads abandon at once
    log-watchdog-event_ --level=log.ERROR-LEVEL "watchdog: $name abandoned after $(wd.max-restarts) restarts — no longer restarting"

/**
Re-arms the GPIO (ext1) wake for the next deep-sleep from installed apps' triggers. Reads
  each declared pin's current level on device and asks $resolve-wake-arm for the single ext1
  mode/mask: a pin declared with both gpio-high and gpio-low arms the OPPOSITE of its current
  level ("wake on change"); high-only arms wake-on-high (legacy); low-only arms wake-on-low.
  Call this just before deep-sleep so the level read reflects the settled post-observe state.
*/
arm-wakeups inventory/Inventory -> none:
  high-pins := []
  low-pins := []
  inventory.apps.do: | _ a/InstalledApp |
    a.triggers.gpio-high.do: high-pins.add it
    a.triggers.gpio-low.do: low-pins.add it
  if high-pins.is-empty and low-pins.is-empty: return
  levels := read-pin-levels (high-pins + low-pins)
  arm/WakeArm? := resolve-wake-arm --high-pins=high-pins --low-pins=low-pins --levels=levels
  if arm == null: return
  esp32.enable-external-wakeup arm.mask arm.on-any-high
  print "supervisor: armed ext1 wake mask=0x$(%x arm.mask) on-any-high=$arm.on-any-high"

/**
Reads each pin's current input level (0/1) into a pin->level map. Active-low sensors
  (reed-to-GND, the GPIO0 BOOT button) use a pull-up, so a resting pin reads high. On-device
  only — the gpio read throws on host; arm-wakeups is exercised only on hardware.
*/
read-pin-levels pins/List -> Map:
  levels := {:}
  pins.do: | pin/int |
    if not (levels.contains pin):
      p := gpio.Pin pin --input --pull-up
      try: levels[pin] = p.get
      finally: p.close
  return levels

/** Spawns the hub in its own process: the three rings, the Print/Log capture
    providers, plus the Telemetry (drain hub), Trace, and Control providers. */
spawn-remoting_ -> none:
  spawn::
    catch --trace:
      metric := TelemetryBuffer --cap=128
      prints := PrintRing --cap=64
      logs := LogRing --cap=64
      (PrintCaptureProvider prints).install
      (LogCaptureProvider logs).install
      (TelemetryServiceProvider --metric=metric --prints=prints --logs=logs).install
      (TraceServiceProvider logs).install
      // ControlService reads the NVS config blob live (its own bucket handle in
      // this spawned process), so a `set` drained later this wake is visible.
      config-bucket := storage.Bucket.open --flash BUCKET-NAME
      control := ControlServiceProvider:: load-config config-bucket
      control.install
      pc := ProfileControlServiceProvider
      pc.install
      pr := ProfileResultServiceProvider
      pr.install
      print "supervisor: print + log + telemetry + trace + control + profile providers registered"
      while true: sleep (Duration --s=3600)  // outlive the wake window; deep-sleep ends it

/**
Records a supervisor-originated watchdog lifecycle line at the given $level via
  the standard `log` package, which the hub's LogCaptureProvider captures into the
  LogRing (and tees to serial). Delivery northbound is best-effort under the
  forwarding gate, like all telemetry; the once-only "abandoned" event is not a
  delivery guarantee — durable health-event delivery is a follow-up (issue #3).
*/
log-watchdog-event_ text/string --level/int=log.WARN-LEVEL -> none:
  log.log level text

// Node-internal monotonic run id stamped onto each arm so the run-loop watcher can tell
// a fresh arm from a still-standing goal. Never on the wire (porta correlates by session).
profile-run-id_ := 0

/**
Applies a `profile` command by arming or disarming the app's goal in ProfileControlService
  (the supervisor is a write-client; the remoting provider holds the goal). `start` stamps a
  fresh run id; `stop` clears the goal.
*/
apply-profile command/NodeCommand -> none:
  control := ProfileControlServiceClient
  control.open
  try:
    if command.action == "stop":
      control.disarm command.name
    else:
      profile-run-id_++
      control.arm command.name --duration-s=command.duration-s --continuous=command.continuous --run-id=profile-run-id_
  finally:
    control.close

// Maps an enriched wire entry to its policy stream key, or null for the always-deliver
// subset (panic). metric → "telemetry", print → "print", log → "log".
stream-of-entry_ entry/Map -> string?:
  kind := entry.get "kind"
  if kind == "metric": return "telemetry"
  if kind == "print": return "print"
  if kind == "log": return "log"
  return null   // panic → no stream gate

/**
Drains the telemetry rings (a client call to the spawned provider) and ships the
  subset the resolved forwarding policy makes eligible as a JSONL "data?id=" WRQ.
The rings are always drained (bounded RAM); only policy-eligible entries ship, and
  the FATAL/panic must-deliver subset always does. The radio is brought up only when
  something is eligible — an all-off node stays dark. Best-effort: an unexpected failure
  is traced; an expected gateway transient (deadline / TFTP retry exhaustion, see
  $transient-gateway-error) is degraded to a WARN and reported via the return value.
The optional $due map is the always-on per-stream cadence gate: when non-null, an
  entry whose stream key is absent from $due is held back this window (panic and any
  non-stream entry always pass). Deep-sleep passes no $due and coalesces every wake.
Returns whether an expected gateway transient was degraded here. An expired OUTER
  deadline (the always-on FLUSH-CAP) re-throws out of this internal catch by SDK catch
  semantics, so the always-on caller — not this function — counts that case.
*/
flush-telemetry_ bucket/storage.Bucket id/string gw/GatewayConfig --due/Map?=null -> bool:
  e := catch --trace=(: | ex _ | not transient-gateway-error ex):
    tclient := TelemetryServiceClient
    tclient.open
    entries := []
    try:
      entries = tclient.drain
    finally:
      tclient.close
    policy := load-forward-policy bucket
    shippable := entries.filter: | entry/Map |
      s := stream-of-entry_ entry
      cadence-ok := (due == null) or (s == null) or (due.contains s)
      (should-ship entry policy) and cadence-ok
    if not shippable.is-empty:
      body := build-data-body shippable
      gw-client := (WifiTransport --host=gw.host --port=gw.port).connect
      try:
        gw-client.put "data?id=$id" body
        print "supervisor: shipped $(shippable.size) telemetry entr(ies)"
      finally:
        gw-client.close
  if e == null: return false
  if transient-gateway-error e:
    log.warn "telemetry flush hit gateway timeout" --tags={"err": "$e"}
    return true
  return false

/**
Drains buffered profile results (a client call to the spawned ProfileResultService) and
  ships each as a raw "profile?id=" WRQ — the blob is porta's verbatim Profiler.encode
  bytes; porta correlates it to the node's armed session and assigns the seq. Best-effort,
  mirroring flush-telemetry_: an expected gateway transient is degraded to a WARN, anything
  else is traced. No-op (no radio bring-up) when nothing is buffered.
*/
flush-profile-results_ id/string gw/GatewayConfig -> none:
  // Unlike flush-telemetry_, transient gateway errors here are not surfaced to poll_timeouts — profile delivery is a best-effort diagnostic side-channel.
  catch --trace=(: | ex _ | not transient-gateway-error ex):
    rclient := ProfileResultServiceClient
    rclient.open
    pending := []
    try:
      pending = rclient.drain
    finally:
      rclient.close
    if pending.is-empty: return
    gw-client := (WifiTransport --host=gw.host --port=gw.port).connect
    try:
      pending.do: | p/Map |
        gw-client.put "profile?id=$id" p["blob"]
        print "supervisor: shipped profile result for $(p["app"]) ($(p["blob"].size) B)"
    finally:
      gw-client.close
