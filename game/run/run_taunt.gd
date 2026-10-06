class_name RunTaunt
extends Node

## The taunt card (D-TAUNT, RFC 0008 B2): the one line floor five's boss below
## fires when its bravest are bested, shown once per body per run as a single
## silent-film intertitle on the owning peer's own screen.
##
## A flat sibling of `RunState` and `RunLevelUp` under `arena.tscn`, reached as
## `arena.run_taunt`, and shaped like `RunLevelUp`: a line for the authority's own
## body opens here, and one for a remote body travels to its owner over a
## per-peer RPC, because a peer's screens exist only on that peer.
##
## The oracle resends every still-armed taunt on each hello, so "once" is kept
## on the authority, in `RunState.taunts_shown`, and consumed on delivery rather
## than on receipt: an actor no body here carries, or an owner not connected, has
## seen nothing, so a later resend may still show it. A body that is dead or at
## game over has its line consumed and dropped — it belongs to a run that just
## ended, and the oracle re-arms it for the next.
##
## The card never opens over another modal. A line that arrives while one is up,
## or while the body is downed or its floor is still loading, is held and shown on
## the first frame none of that is true. It is never shown to a scripted,
## `--skip-intro` or bot body at all (`card_suppressed`): a harness has nobody to
## answer a modal, so a line meant for one is consumed and dropped, and the body
## is never frozen by it.
##
## Nothing here logs, audits or reports: the card and the gate are its only
## effects, and every miss is the silent no-op `Arena._on_vitals_received` makes.

enum Presentation { DROP, HOLD, OPEN }

## Whether this process shows the card to its own bodies at all. Set once per
## launch by `GameBootstrap._ready` from `GameBootstrap.taunt_card_suppressed`;
## false everywhere else, which is every human-facing launch and every suite.
## Read only where a card would be presented on this process — never by the
## authority's send to a remote owner, whose own process decides for itself.
## Also gates the offline cap's card (`BottomScreen.OFFLINE_CARD_TEXT`, D-BOTTOM),
## which rides this card's node; no taunt can arrive offline, with no oracle.
var card_suppressed := false

# `actor_id -> {"line": String, "gated": bool}` for every line waiting behind a
# modal on this process. `gated` is true for a line this process delivered to its
# own body, whose gate entry it wrote and may watch; false for one a remote
# authority sent, since that gate lives on the authority and is never read here.
var _held: Dictionary = {}


func _ready() -> void:
	OracleLink.taunt_received.connect(_on_taunt_received)


## Every held line, re-read each frame: shown once nothing is in its way, dropped
## once its body can no longer see it.
func _process(_delta: float) -> void:
	if _held.is_empty():
		return
	var arena := _arena()
	for actor_id: String in _held.keys():
		var entry: Dictionary = _held[actor_id]
		var player: PlayerActor = null
		if arena != null:
			player = arena.actor_for_id(actor_id) as PlayerActor
		if (
			player == null
			or card_suppressed
			or (bool(entry["gated"]) and not arena.run_state._has_shown_taunt(actor_id))
		):
			_held.erase(actor_id)
			continue
		var presentation := _classify(player)
		if presentation == Presentation.HOLD:
			continue
		_held.erase(actor_id)
		if presentation == Presentation.OPEN:
			_open_card(player, String(entry["line"]))


## Delivers `boss_name`'s line to the body `actor_id` names, once per run. True
## when the line was delivered and its gate consumed — opened, held, sent to a
## connected owner, or dropped for a dead or suppressed body — and false when
## nothing reached anybody, which leaves the gate clear for a later resend.
## The authority's alone: the gate is authoritative state.
func show_taunt_for(actor_id: String, boss_name: String, text: String) -> bool:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return false
	var run_state := arena.run_state
	if run_state._has_shown_taunt(actor_id):
		return false
	var player := arena.actor_for_id(actor_id) as PlayerActor
	if player == null:
		return false
	var line := "%s\n\n%s" % [boss_name, text]
	var peer_id := player.owner_peer_id
	# A dead body's line is consumed wherever its owner is: its run just ended.
	if _classify(player) != Presentation.DROP:
		if peer_id == multiplayer.get_unique_id():
			_deliver_local(player, line)
		elif run_state._peer_is_connected(peer_id):
			_present_taunt_card.rpc_id(peer_id, peer_id, line)
		else:
			return false
	run_state._mark_taunt_shown(actor_id)
	return true


## `OracleLink.taunt_received`'s adapter: the frame's fields, nothing decided.
func _on_taunt_received(actor_id: String, taunt: Dictionary) -> void:
	show_taunt_for(actor_id, str(taunt.get("boss_name", "")), str(taunt.get("text", "")))


## Whether `player` can be shown the card right now, from its body and its own
## screens alone. Dead or at game over drops the line; downed, the death beat,
## any other modal, or a floor still loading holds it.
func _classify(player: PlayerActor) -> Presentation:
	if player.is_dead or player.is_game_over:
		return Presentation.DROP
	var arena := _arena()
	if (
		player.is_downed
		or player._death_beat_holding
		or player.is_other_modal_open()
		or (arena != null and not arena.is_floor_loaded())
	):
		return Presentation.HOLD
	return Presentation.OPEN


## A line for a body this process owns. Suppressed, it is dropped here — the
## caller has already consumed its gate — so nothing is held and nothing freezes.
func _deliver_local(player: PlayerActor, line: String) -> void:
	if card_suppressed:
		return
	if _classify(player) == Presentation.OPEN:
		_open_card(player, line)
		return
	_held[player.actor_id] = {"line": line, "gated": true}


## The owner's half of a remote delivery. It classifies its own body — only it
## can see its own screens — and never reads or writes the gate, which lives on
## the authority: a line held here is dropped only by its own body dying or by
## this process's suppression.
@rpc("authority", "call_remote", "reliable")
func _present_taunt_card(target_peer_id: int, line: String) -> void:
	var arena := _arena()
	if arena == null or target_peer_id != multiplayer.get_unique_id() or card_suppressed:
		return
	var player := arena.actor_for_peer(target_peer_id)
	if player == null:
		return
	match _classify(player):
		Presentation.OPEN:
			_open_card(player, line)
		Presentation.HOLD:
			_held[player.actor_id] = {"line": line, "gated": false}


func _open_card(player: PlayerActor, line: String) -> void:
	var card := player._taunt_card()
	if card != null:
		card.play_one(line)


func _arena() -> Arena:
	return get_parent() as Arena
