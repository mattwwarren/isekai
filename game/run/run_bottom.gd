class_name RunBottom
extends Node

## The false bottom and the return (D-BOTTOM, D-RETURN, RFC 0008 B3). Floor
## ten's boss falls and the floors below open: every live body is asked, once,
## whether it goes back up or goes on. Going on is the stairs down, as on any
## floor. Going back is final — floor ten's stairs stay shut to that body — and
## its run ends alive once it stands in the hub (D-HUB), with one `returned`
## frame to the oracle and no ledger prune: what it held, it keeps.
##
## Offline (no `--oracle`) the descent ends at ten (RFC 0010 B4): the only answer
## is "go back", and the stairs never open. Which it is, is the authority's call
## at the ask, recorded as the entry's `offline` flag and replicated with it, so
## a remote client never reads its own launch flags for it (D-JOIN).
##
## A flat sibling of `RunState`, `RunLevelUp` and `RunTaunt` under `arena.tscn`,
## reached as `arena.run_bottom`. The answers live on `RunState.bottom_answers`,
## which owns the run snapshot, so a joining peer reads its question from the
## same sync every other per-body run dictionary rides; this node holds only the
## rules. The authority decides every answer (D-AUTH): a remote body's screen
## asks over one RPC and closes on the replicated state change.
##
## Settlement is a per-physics-tick position check (D-SIM), never a clock.

## Where a body stands with the question. No entry is "never asked".
const ASKED := "asked"
const BACK := "back"
const ON := "on"
const RETURNED := "returned"
## The two answers a screen sends.
const GO_BACK := "go_back"
const GO_ON := "go_on"
## The replicated field recording the authority's offline decision.
const OFFLINE_KEY := "offline"
## The false bottom is the first boss floor (D-CADENCE).
const BOTTOM_FLOOR := LocalFloorGenerator.BOSS_FLOOR_INTERVAL

## Whether the authority answers at the ask for the bodies this process owns:
## "go back" offline, "go on" online. Set once per launch by
## `GameBootstrap._ready` from `GameBootstrap.bottom_auto_answers` — a scripted
## capture or `--skip-intro` has nobody at the keys — and false for every human
## launch, every bot, and every suite. A remote client reads it on its own screen for its own body.
var auto_answer := false


## Floor ten's clear asks every live body that has no answer yet, at most once
## each. Called by `Arena._on_floor_clear` before its once-per-floor reward
## returns early, so a re-entered cleansed floor ten re-clears through here too — and asks
## nobody, since every body standing on it already has an entry.
func on_floor_clear(floor: int, floor_doc: Dictionary) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	if not _is_bottom(floor, floor_doc):
		return
	var asked_any := false
	for child in arena.actors.get_children():
		if child is PlayerActor and _ask(child as PlayerActor, floor):
			asked_any = true
	if asked_any:
		arena._sync_run_state_to_all_players()


## Both answers for a live body on an active run, only "go back" for one asked
## offline, and none otherwise: a dead body, one at game over, or a run that has
## ended is never asked and never shown the screen (D-DEATH's "no panel with no
## available answer"). A body never asked gets both; nothing decides on that.
func available_answers(player: PlayerActor) -> Array:
	var arena := _arena()
	if (
		arena == null
		or player == null
		or not arena.run_state.is_active()
		or player.is_dead
		or player.is_game_over
	):
		return []
	return [GO_BACK] if is_offline_for(player) else [GO_BACK, GO_ON]


## Whether `player` was asked offline, read only from the replicated entry the
## authority wrote at the ask (D-JOIN): never from this process's own loader. No
## entry, or an entry without the key, reads as online.
func is_offline_for(player: PlayerActor) -> bool:
	var arena := _arena()
	if arena == null or player == null:
		return false
	var entry: Variant = arena.run_state.bottom_answers.get(player.actor_id)
	return entry is Dictionary and bool((entry as Dictionary).get(OFFLINE_KEY, false))


## `ASKED`, `BACK`, `ON`, `RETURNED`, or empty for a body never asked.
func state_for(player: PlayerActor) -> String:
	var arena := _arena()
	if arena == null or player == null:
		return ""
	var entry: Variant = arena.run_state.bottom_answers.get(player.actor_id)
	return String((entry as Dictionary).get("state", "")) if entry is Dictionary else ""


## Takes one body's answer. Only from `ASKED`, so a second answer — a press
## re-sent after a reply was lost, or a late one landing after a re-press — is
## refused with no state change. The authority's alone.
func answer(player: PlayerActor, choice: String) -> bool:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or player == null:
		return false
	if state_for(player) != ASKED or not available_answers(player).has(choice):
		return false
	var entry: Dictionary = arena.run_state.bottom_answers[player.actor_id]
	entry["state"] = BACK if choice == GO_BACK else ON
	print("bottom: %s answered %s on floor %d" % [player.actor_id, choice, int(entry["floor"])])
	arena._sync_run_state_to_all_players()
	return true


## The owner's answer, checked against the body the sender actually owns. No
## result RPC: the run-state sync `answer` sends is what closes the screen.
@rpc("any_peer", "call_remote", "reliable")
func _request_bottom_answer(actor_id: String, choice: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	if SenderGuard.refuses_claim(player, actor_id, sender_id, "_request_bottom_answer"):
		return
	answer(player, choice)


## Whether `player` may take the stairs down from the floor it is on. Anywhere
## but the false bottom, yes. There, only a body that went on, and never offline:
## a body that went back never descends, and one never asked — a body that
## arrived after the clear — is asked now and waits for its answer like everyone
## else.
func gate_stairs(player: PlayerActor) -> bool:
	var arena := _arena()
	if arena == null or not _is_bottom(arena.floor_index, arena.floor_state.floor_doc):
		return true
	if player == null:
		return false
	match state_for(player):
		ON:
			return not is_offline_for(player)
		"":
			if _ask(player, arena.floor_index):
				arena._sync_run_state_to_all_players()
	return false


## Every body that went back and has reached the hub ends its run here, once:
## settling moves it to `RETURNED`, and only `BACK` bodies are polled.
func _physics_process(_delta: float) -> void:
	var arena := _arena()
	if (
		arena == null
		or not arena.is_multiplayer_authority()
		or arena.run_state.bottom_answers.is_empty()
		or not arena.run_state.is_active()
		or not arena.is_floor_loaded()
	):
		return
	for child in arena.actors.get_children():
		if not child is PlayerActor or child.is_queued_for_deletion():
			continue
		var player := child as PlayerActor
		if state_for(player) != BACK or player.is_dead or player.is_game_over:
			continue
		if arena.floor_transitions.is_in_the_hub(player):
			_settle(player)


## The run ends once every body still here has returned or is at game over, and
## at least one returned — through the game-over screen's own path, with its own
## line (R1). A body dead in its beat is neither: it blocks this, and its own
## settlement ends the run instead (`GameOverFlow._no_living_player_remains`).
## Also called when a body leaves (`Arena.despawn_player`).
func check_run_end() -> bool:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or not arena.run_state.is_active():
		return false
	var returned: PlayerActor = null
	for child in arena.actors.get_children():
		if not child is PlayerActor or child.is_queued_for_deletion():
			continue
		var player := child as PlayerActor
		if player.is_game_over:
			continue
		if state_for(player) != RETURNED:
			return false
		returned = player
	if returned == null:
		return false
	arena.game_over.end_game(returned, GameOverFlow.GAME_OVER_RETURNED)
	return true


## The question goes out once per body: an entry of any state is an answer, or a
## question already open. A body with no available answer is never asked. The
## authority's alone (D-AUTH), and the one place the loader's offline predicate
## is read: the flag rides the entry to every peer.
func _ask(player: PlayerActor, floor: int) -> bool:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return false
	var answers := arena.run_state.bottom_answers
	if answers.has(player.actor_id) or available_answers(player).is_empty():
		return false
	var offline := arena.floor_loader.is_offline()
	var state := ASKED
	var local_peer_id := multiplayer.get_unique_id() if multiplayer.has_multiplayer_peer() else 1
	if auto_answer and player.owner_peer_id == local_peer_id:
		state = BACK if offline else ON
	answers[player.actor_id] = {"state": state, "floor": floor, OFFLINE_KEY: offline}
	print(
		"bottom: %s asked on floor %d (%s, offline=%s)" % [player.actor_id, floor, state, offline]
	)
	return true


## A body that went back and stands in the hub: its run ends alive. The frame
## names the floor it was asked on as the deepest it reached; its taunt re-arms
## (D-TAUNT), as the oracle's does on this frame.
func _settle(player: PlayerActor) -> void:
	var arena := _arena()
	var entry: Dictionary = arena.run_state.bottom_answers[player.actor_id]
	EventSink.submit_returned({"actor": player.actor_id, "deepest_floor": int(entry["floor"])})
	arena.run_state._clear_taunt_shown(player.actor_id)
	entry["state"] = RETURNED
	if not check_run_end():
		arena._sync_run_state_to_all_players()


## The false bottom is the first boss floor, and only while it has its boss: a
## bossless document for floor ten — a hand-authored fixture — has no bottom.
func _is_bottom(floor: int, floor_doc: Dictionary) -> bool:
	return floor == BOTTOM_FLOOR and floor_doc.has("boss")


func _arena() -> Arena:
	return get_parent() as Arena
