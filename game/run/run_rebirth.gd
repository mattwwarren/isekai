class_name RunRebirth
extends Node

## What coming back costs. The offer a dying player is shown, the price each
## option charges against the run's own counters, and the four RPCs that carry
## the choice between the authority and the peer making it.
##
## A flat sibling of `RunState` under `arena.tscn`, reached as
## `arena.run_rebirth`, matching every other extracted component's placement.
## The counters themselves stay on `RunState` — this spends them, it does not
## own them.

## What letting a skill fade costs the ledger.
const OFFLINE_SKILL_DECAY := 25.0


func _arena() -> Arena:
	return get_parent() as Arena


func rebirth_options(player: PlayerActor) -> Array:
	var options: Array = []
	if player == null:
		return options
	var run_state := _arena().run_state
	if run_state.embers > 0:
		(
			options
			. append(
				{
					"id": "ember",
					"name": "Burn an ember",
					"description": "Come back unchanged. %d ember(s) remain." % run_state.embers,
				}
			)
		)
	for skill: Dictionary in SkillLedger.skills_for(player.actor_id):
		var skill_id := String(skill.get("id", ""))
		var option_id := skill_id if skill_id.begins_with("skill:") else "skill:%s" % skill_id
		(
			options
			. append(
				{
					"id": option_id,
					"name": "Let %s fade" % String(skill["name"]),
					"description":
					"Sacrifice %.0f proficiency from this skill." % OFFLINE_SKILL_DECAY,
				}
			)
		)
	(
		options
		. append(
			{
				"id": "scar",
				"name": "Take a scar",
				"description":
				"Return without spending a resource; lose 8 maximum HP permanently this run.",
			}
		)
	)
	return options


func rebirth(player: PlayerActor, option_id: String) -> bool:
	var run_state := _arena().run_state
	if not run_state.active or player == null or player.is_game_over:
		return false
	var valid_option := false
	for option: Dictionary in rebirth_options(player):
		if String(option.get("id", "")) == option_id:
			valid_option = true
			break
	if not valid_option:
		return false
	if option_id == "ember":
		if run_state.embers <= 0:
			return false
		run_state.embers -= 1
	elif option_id.begins_with("skill:"):
		var skill_id := option_id.trim_prefix("skill:")
		for skill: Dictionary in SkillLedger.skills_for(player.actor_id):
			var stored_skill_id := String(skill.get("id", ""))
			if stored_skill_id == option_id or stored_skill_id == skill_id:
				skill_id = stored_skill_id
				break
		if not SkillLedger.sacrifice_skill(player.actor_id, skill_id, OFFLINE_SKILL_DECAY):
			return false
	elif option_id == "scar":
		run_state.scars += 1
	else:
		return false
	run_state.rebirths += 1
	run_state.apply_to_player(player)
	run_state.changed.emit()
	return true


@rpc("any_peer", "call_remote", "reliable")
func _request_rebirth_choice(actor_id: String, option_id: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	if (
		player == null
		or player.actor_id != actor_id
		or not arena.game_over._rebirth_waiting
		or not arena.game_over._dying_players.has(player)
	):
		_send_rebirth_result(
			sender_id, actor_id, false, "That rebirth choice is no longer available."
		)
		return
	var accepted := arena.game_over.complete_rebirth(player, option_id)
	_send_rebirth_result(
		sender_id,
		actor_id,
		accepted,
		"That rebirth choice is no longer valid." if not accepted else "",
	)


func _send_rebirth_result(peer_id: int, actor_id: String, accepted: bool, message: String) -> void:
	var run_state := _arena().run_state
	if peer_id == multiplayer.get_unique_id() or not run_state._peer_is_connected(peer_id):
		return
	_receive_rebirth_result.rpc_id(
		peer_id, peer_id, actor_id, accepted, message, run_state.snapshot()
	)


@rpc("authority", "call_remote", "reliable")
func _present_rebirth(target_peer_id: int, options: Array, run_snapshot: Dictionary) -> void:
	var player := _arena().run_state._apply_run_snapshot(target_peer_id, run_snapshot)
	if player == null:
		return
	var screen := player.screens.rebirth_screen()
	if screen == null:
		return
	screen.open(player, options)


@rpc("authority", "call_remote", "reliable")
func _receive_rebirth_result(
	target_peer_id: int,
	actor_id: String,
	accepted: bool,
	message: String,
	run_snapshot: Dictionary,
) -> void:
	var run_state := _arena().run_state
	var player := run_state._apply_run_snapshot(target_peer_id, run_snapshot, actor_id)
	if player == null:
		return
	run_state._refresh_build(player)
	var screen := player.screens.rebirth_screen()
	if screen != null:
		screen.resolve_choice(accepted, message)
