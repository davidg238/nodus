// Copyright (c) 2026 Ekorau LLC

// device/node_command.toit — on-device decode of a gateway command and its
// application to the node's goal-app map. The wire form mirrors
// gateway/command.toit (decode only; the device never encodes commands).
import encoding.json

VERB-RUN ::= "run"
VERB-STOP ::= "stop"
VERB-SET-FORWARD ::= "set-forward"
VERB-SET ::= "set"
VERB-SET-MODE ::= "set-mode"
VERB-SET-NAME ::= "set-name"
VERB-REBOOT ::= "reboot"
VERB-PROFILE ::= "profile"

/** One command pulled from the gateway, as a verb plus its argument map. */
class NodeCommand:
  verb/string
  args/Map
  constructor .verb .args:

  /** Decodes a command from its JSON wire form $bytes. */
  static decode bytes/ByteArray -> NodeCommand:
    obj := json.decode bytes
    a := {:}
    obj.do: | key value | if key != "verb": a[key] = value
    return NodeCommand obj["verb"] a

  name -> string?: return args.get "name"
  crc -> int?: return args.get "crc"
  size -> int?: return args.get "size"
  is-set-forward -> bool: return verb == VERB-SET-FORWARD
  is-set -> bool: return verb == VERB-SET
  is-set-mode -> bool: return verb == VERB-SET-MODE
  is-set-name -> bool: return verb == VERB-SET-NAME
  is-reboot -> bool: return verb == VERB-REBOOT
  app -> string?: return args.get "app"
  config-key -> string?: return args.get "key"
  config-value -> any: return args.get "value"
  mode -> string?: return args.get "mode"
  is-run -> bool: return verb == VERB-RUN
  is-stop -> bool: return verb == VERB-STOP
  is-profile -> bool: return verb == VERB-PROFILE
  action -> string?: return args.get "action"
  duration-s -> int: return args.get "duration_s" --if-absent=: 0
  continuous -> bool: return args.get "continuous" --if-absent=: false

/**
Applies $command to the goal-app map $goal (name → {"size","crc","triggers",
  "runlevel","lifecycle","arguments"}, the shape GoalState.parse consumes). A run sets/replaces
  its app; a stop removes it; set, set-mode, set-name, and set-forward do not affect the app set.
*/
apply-to-goal goal/Map command/NodeCommand -> none:
  if command.verb == VERB-RUN:
    goal[command.args["name"]] = {
      "size": command.args["size"],
      "crc": command.args["crc"],
      "triggers": command.args.get "triggers" --if-absent=: {:},
      "runlevel": command.args.get "runlevel" --if-absent=: 3,
      "lifecycle": command.args.get "lifecycle" --if-absent=: "run-once",
      "arguments": command.args.get "arguments" --if-absent=: [],
    }
  else if command.verb == VERB-STOP:
    goal.remove command.args["name"]
