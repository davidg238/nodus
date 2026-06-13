// Copyright (c) 2026 Ekorau LLC

// device/inventory_test.toit
import expect show *
import uuid
import nodus.goal_state show GoalState App
import nodus.triggers show Triggers
import nodus.inventory show Inventory InstalledApp

make-goal crc/int -> GoalState:
  t := Triggers --interval-s=60
  a := App --name="payload" --size=10 --crc=crc --triggers=t --runlevel=3
  return GoalState {"payload": a}

main:
  id := uuid.Uuid.uuid5 "porta" "x"

  // empty inventory → everything must be fetched
  r0 := Inventory.empty.reconcile (make-goal 111)
  expect-equals 1 r0.to-fetch.size
  expect-equals 0 r0.to-schedule.size

  // matching crc → schedule from flash, no fetch
  t60 := Triggers --interval-s=60
  installed-payload := InstalledApp --name="payload" --id=id --size=10 --crc=111 --triggers=t60 --runlevel=3
  inv := Inventory {"payload": installed-payload}
  r1 := inv.reconcile (make-goal 111)
  expect-equals 0 r1.to-fetch.size
  expect-equals 1 r1.to-schedule.size

  // changed crc → fetch
  r2 := inv.reconcile (make-goal 222)
  expect-equals 1 r2.to-fetch.size

  // app removed from goal → to-remove
  r3 := inv.reconcile (GoalState {:})
  expect-equals 1 r3.to-remove.size

  // multi-app reconcile: keep (same crc → schedule), add (new → fetch), drop (absent → remove)
  t60b := Triggers --interval-s=60
  installed-keep := InstalledApp --name="keep" --id=id --size=10 --crc=111 --triggers=t60b --runlevel=3
  installed-drop := InstalledApp --name="drop" --id=id --size=10 --crc=222 --triggers=t60b --runlevel=3
  inv-multi := Inventory {"keep": installed-keep, "drop": installed-drop}
  t60c := Triggers --interval-s=60
  app-keep := App --name="keep" --size=10 --crc=111 --triggers=t60c --runlevel=3
  app-add := App --name="add" --size=20 --crc=333 --triggers=t60c --runlevel=3
  goal-multi := GoalState {"keep": app-keep, "add": app-add}
  r4 := inv-multi.reconcile goal-multi
  expect-equals 1 r4.to-fetch.size
  expect-equals 1 r4.to-schedule.size
  expect-equals 1 r4.to-remove.size
  expect-equals "add" (r4.to-fetch[0] as App).name
  expect-equals "keep" (r4.to-schedule[0] as InstalledApp).name
  expect-equals "drop" (r4.to-remove[0] as InstalledApp).name

  // managed hot-start/stop deltas (always-on reconcile).
  t := Triggers --boot
  loop-a := InstalledApp --name="a" --id=id --size=1 --crc=1 --triggers=t --runlevel=3 --lifecycle="run-loop"
  loop-b := InstalledApp --name="b" --id=id --size=1 --crc=1 --triggers=t --runlevel=3 --lifecycle="run-loop"
  once-c := InstalledApp --name="c" --id=id --size=1 --crc=1 --triggers=t --runlevel=3  // run-once (default)
  managed-inv := Inventory {"a": loop-a, "b": loop-b, "c": once-c}

  // Nothing running yet: both run-loop apps want starting; the run-once app is excluded.
  start0 := managed-inv.managed-to-start {}
  expect-equals 2 start0.size
  start0-names := start0.map: (it as InstalledApp).name
  expect (start0-names.contains "a")
  expect (start0-names.contains "b")
  expect-not (start0-names.contains "c")
  expect-equals [] (managed-inv.managed-to-stop {})

  // "a" already running: only "b" wants starting; nothing to stop.
  expect-equals ["b"] ((managed-inv.managed-to-start {"a"}).map: (it as InstalledApp).name)
  expect-equals [] (managed-inv.managed-to-stop {"a"})

  // Both running: nothing to start. A running name no longer installed must be stopped.
  expect-equals [] (managed-inv.managed-to-start {"a", "b"})
  expect-equals ["gone"] (managed-inv.managed-to-stop {"a", "gone"})

  // A still-installed, still-running payload whose image id changed is neither started
  // nor stopped: those helpers key on name. The image swap is surfaced by managed-to-update,
  // which keys on the running image id.
  id-v2 := uuid.Uuid.uuid5 "" "a-v2"
  updated-a := InstalledApp --name="a" --id=id-v2 --size=2 --crc=2 --triggers=t --runlevel=3 --lifecycle="run-loop"
  updated-inv := Inventory {"a": updated-a}
  expect-equals [] (updated-inv.managed-to-start {"a"})
  expect-equals [] (updated-inv.managed-to-stop {"a"})

  // managed-to-update: running id differs from the installed id → the payload needs an
  // in-place hot-swap (stop old, uninstall old image, start new).
  expect-equals ["a"] ((updated-inv.managed-to-update {"a": id}).map: (it as InstalledApp).name)
  // Same id running → no update (already on the installed image).
  expect-equals [] (updated-inv.managed-to-update {"a": id-v2})
  // A payload not currently running (name absent from the running map) is not an update —
  // that's the managed-to-start case, not a swap of a live container.
  expect-equals [] (updated-inv.managed-to-update {:})
  // run-once apps are never managed/hot-swapped, even with a changed id.
  once-inv := Inventory {"c": (InstalledApp --name="c" --id=id-v2 --size=1 --crc=2 --triggers=t --runlevel=3)}
  expect-equals [] (once-inv.managed-to-update {"c": id})

  // encode/decode round-trip
  tree := inv.encode
  back := Inventory.decode tree
  expect-equals 111 (back.apps["payload"] as InstalledApp).crc
  expect-equals id (back.apps["payload"] as InstalledApp).id
  expect-equals 60 (back.apps["payload"] as InstalledApp).triggers.interval-s
  expect-equals "payload" (back.apps["payload"] as InstalledApp).name

  // to-goal-map reconstructs the goal-app map (GoalState.parse shape) from inventory.
  blink-id := uuid.Uuid #[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15]
  a := InstalledApp --name="blink" --id=blink-id --size=2048 --crc=999 --triggers=(Triggers --interval-s=30) --runlevel=3
  gm := (Inventory {"blink": a}).to-goal-map
  expect-equals 2048 gm["blink"]["size"]
  expect-equals 999 gm["blink"]["crc"]
  expect-equals 30 gm["blink"]["triggers"]["interval"]
  expect-equals 3 gm["blink"]["runlevel"]
  expect-structural-equals {:} Inventory.empty.to-goal-map

  // prune-missing drops apps whose image id is gone, keeps the present ones.
  id-a := uuid.Uuid #[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1]
  id-b := uuid.Uuid #[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,2]
  app-a := InstalledApp --name="a" --id=id-a --size=1 --crc=1 --triggers=(Triggers) --runlevel=3
  app-b := InstalledApp --name="b" --id=id-b --size=1 --crc=1 --triggers=(Triggers) --runlevel=3
  inv-p := Inventory {"a": app-a, "b": app-b}
  // Only id-a is still installed → "b" is dropped.
  dropped := inv-p.prune-missing [id-a]
  expect-equals 1 dropped.size
  expect-equals "b" dropped[0]
  expect (inv-p.apps.contains "a")
  expect (not inv-p.apps.contains "b")
  // Nothing installed → both dropped, inventory empty.
  inv2 := Inventory {"a": app-a}
  expect-equals 1 (inv2.prune-missing []).size
  expect inv2.apps.is-empty
  // All present → nothing dropped.
  dropped3 := (Inventory {"a": app-a}).prune-missing [id-a, id-b]
  expect-equals 0 dropped3.size

  // lifecycle survives the NVS encode->decode round-trip and appears in to-goal-map,
  // defaulting to run-once when an older stored tree omits it.
  vin-app := InstalledApp --name="vin" --id=(uuid.Uuid.uuid5 "" "vin") --size=10 --crc=20 --triggers=(Triggers --boot) --runlevel=3 --lifecycle="run-loop"
  vin-inv := Inventory {"vin": vin-app}
  round := Inventory.decode vin-inv.encode
  expect-equals "run-loop" round.apps["vin"].lifecycle
  expect-equals "run-loop" (vin-inv.to-goal-map)["vin"]["lifecycle"]
  // Missing key in a stored tree defaults to run-once.
  legacy := Inventory.decode {"apps": {"old": {"id": (uuid.Uuid.uuid5 "" "old").to-byte-array, "size": 1, "crc": 2, "triggers": {"boot": 1}, "runlevel": 3}}}
  expect-equals "run-once" legacy.apps["old"].lifecycle
