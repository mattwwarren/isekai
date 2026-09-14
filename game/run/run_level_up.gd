class_name RunLevelUp
extends Node

## The level curve and the level-up moment: how much XP a level costs, what
## three upgrades a crossing offers, and the four RPCs that carry the player's
## pick between the authority and the peer making it.
##
## A flat sibling of `RunState` under `arena.tscn`, reached as
## `arena.run_level_up`, matching every other extracted component's placement.
## The counters it reads and spends — `level`, `experience`, `pending_level_ups`,
## `upgrade_levels` — stay on `RunState`, which owns the run snapshot they
## travel in. `add_experience` also stays there: it is the accumulator the
## defeat and floor-clear ledgers pay into, and it calls back through here only
## for the curve.

const XP_PER_LEVEL := 100
const XP_LEVEL_STEP := 50


func _arena() -> Arena:
	return get_parent() as Arena


func _run_state() -> RunState:
	return _arena().run_state


## Returns the amount of XP needed to move from `target_level` to the next
## level. Keeping the curve here makes combat tuning table-driven and easy to
## change without touching the UI or the floor generator.
##
## Static deliberately: `RunState.add_experience` is the accumulator every XP
## award pays into and it must stay callable on a `RunState` with no arena above
## it — `test_first_loan.gd` builds exactly that to read a snapshot back. A
## static curve keeps the tuning in one place without making the accumulator
## depend on a sibling node being in the tree.
static func xp_required_for_level(target_level: int) -> int:
	return XP_PER_LEVEL + maxi(0, target_level - RunState.START_LEVEL) * XP_LEVEL_STEP


func xp_to_next_level() -> int:
	return xp_required_for_level(_run_state().level)


func experience_percent() -> float:
	var required := xp_to_next_level()
	if required <= 0:
		return 0.0
	return float(_run_state().experience) / float(required) * 100.0


## A level-up is a moment to choose how the run is taking shape. The same
## upgrade definitions used by rooms are sampled from a seed, so the choices
## are reproducible without becoming a fixed class tree.
func level_up_choices() -> Array:
	var run_state := _run_state()
	var rng := run_state._rng_for("level-up:%d" % run_state.level)
	var pool: Array = RunState.UPGRADE_DEFS.duplicate(true)
	for index in range(pool.size() - 1, 0, -1):
		var swap_index := rng.randi_range(0, index)
		var swapped: Variant = pool[index]
		pool[index] = pool[swap_index]
		pool[swap_index] = swapped

	var choices: Array = []
	for definition: Dictionary in pool:
		var id := String(definition["id"])
		var current_level := int(run_state.upgrade_levels.get(id, 0))
		if current_level >= RunState.MAX_UPGRADE_LEVEL:
			continue
		(
			choices
			. append(
				{
					"id": id,
					"name": definition["name"],
					"category": definition["category"],
					"description": definition["description"],
					"level": current_level,
					"next_level": current_level + 1,
				}
			)
		)
		if choices.size() >= 3:
			break
	if choices.is_empty():
		(
			choices
			. append(
				{
					"id": "rest",
					"name": "Rest",
					"category": "survival",
					"description": "Every run upgrade is already at its ceiling.",
					"level": RunState.MAX_UPGRADE_LEVEL,
					"next_level": RunState.MAX_UPGRADE_LEVEL,
				}
			)
		)
	return choices


func choose_level_up(choice_id: String, player: PlayerActor) -> bool:
	var run_state := _run_state()
	if (
		not run_state.active
		or run_state.pending_level_ups <= 0
		or player == null
		or player.is_dead
		or player.is_game_over
	):
		return false
	var selected: Dictionary = {}
	for choice: Dictionary in level_up_choices():
		if String(choice.get("id", "")) == choice_id:
			selected = choice
			break
	if selected.is_empty():
		return false
	if choice_id != "rest":
		run_state._apply_upgrade(choice_id, player)
	run_state.pending_level_ups -= 1
	run_state.changed.emit()
	run_state.build_changed.emit()
	return true


func _complete_level_up(player: PlayerActor, choice_id: String) -> bool:
	var arena := _arena()
	if (
		arena == null
		or not arena.is_multiplayer_authority()
		or player == null
		or player.is_dead
		or player.is_game_over
	):
		return false
	if not choose_level_up(choice_id, player):
		return false
	arena._sync_run_state_to_all_players()
	return true


func _present_level_up_screens() -> void:
	var arena := _arena()
	if arena == null:
		return
	var run_state := arena.run_state
	if not run_state.active or run_state.pending_level_ups <= 0:
		return
	var choices := level_up_choices()
	for child in arena.actors.get_children():
		if (
			not child is PlayerActor
			or (child as PlayerActor).is_dead
			or (child as PlayerActor).is_game_over
		):
			continue
		var player := child as PlayerActor
		var peer_id := player.owner_peer_id
		if peer_id == multiplayer.get_unique_id():
			var screen := player._level_up_screen()
			if screen != null and not screen.is_open():
				screen.open(player, choices)
		elif run_state._peer_is_connected(peer_id):
			_present_level_up.rpc_id(peer_id, peer_id, choices, run_state.snapshot())


@rpc("authority", "call_remote", "reliable")
func _present_level_up(target_peer_id: int, choices: Array, run_snapshot: Dictionary) -> void:
	var player := _run_state()._apply_run_snapshot(target_peer_id, run_snapshot)
	if player == null:
		return
	var screen := player._level_up_screen()
	if screen == null:
		return
	screen.open(player, choices)


@rpc("any_peer", "call_remote", "reliable")
func _request_level_up_choice(actor_id: String, choice_id: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	if player == null or player.actor_id != actor_id:
		_send_level_up_result(
			sender_id, actor_id, false, "That level-up choice is no longer available."
		)
		return
	var accepted := _complete_level_up(player, choice_id)
	_send_level_up_result(
		sender_id,
		actor_id,
		accepted,
		"That level-up choice is no longer valid." if not accepted else "",
	)


func _send_level_up_result(peer_id: int, actor_id: String, accepted: bool, message: String) -> void:
	var run_state := _run_state()
	if peer_id == multiplayer.get_unique_id() or not run_state._peer_is_connected(peer_id):
		return
	_receive_level_up_result.rpc_id(
		peer_id, peer_id, actor_id, accepted, message, run_state.snapshot()
	)


@rpc("authority", "call_remote", "reliable")
func _receive_level_up_result(
	target_peer_id: int,
	actor_id: String,
	accepted: bool,
	message: String,
	run_snapshot: Dictionary,
) -> void:
	var player := _run_state()._apply_run_snapshot(target_peer_id, run_snapshot, actor_id)
	if player == null:
		return
	var screen := player._level_up_screen()
	if screen != null:
		screen.resolve_choice(accepted, message)


func _reconcile_level_up_screen(player: PlayerActor) -> void:
	if player == null or _run_state().pending_level_ups > 0:
		return
	var screen := player._level_up_screen()
	if screen != null:
		screen.close()
