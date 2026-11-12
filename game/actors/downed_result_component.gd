class_name DownedResultComponent
extends Node

## Holds the body's last downed-panel result (RFC 0015 D3, #988) as the
## replicated `downed_result` dict, built by `DownedResult.make`. It replicates
## on change through the `ServerStateSynchronizer` entry
## `DownedResultComponent:downed_result`, and is always replaced wholesale, never
## mutated in place, so a repeat result still re-sends. Cleared at each downing
## and at rebirth (`GameOverFlow`). Only the authority writes it (D-AUTH); clients
## read the replicated copy. The statics below are the only access path, so
## `PlayerActor` carries no accessor for it.

const NODE_NAME := "DownedResultComponent"

var downed_result: Dictionary = {}


static func of(player: Node) -> DownedResultComponent:
	return player.get_node_or_null(NODE_NAME) as DownedResultComponent


static func current(player: Node) -> Dictionary:
	var component := of(player)
	return component.downed_result if component != null else {}


static func clear(player: Node) -> void:
	var component := of(player)
	if component != null:
		component.downed_result = {}
