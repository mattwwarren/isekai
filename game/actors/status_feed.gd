class_name StatusFeed
extends Node

## The status strip's owner-only feed (RFC 0018 H2, #1085). A remote player's
## strip needs five things its own peer cannot read: the verb streak
## (`VerbMomentumComponent` is authority-only), the body's `turns_taken` (in no
## synchronizer, so a guest cannot count a backlash or a rider down), the open
## chain windows (read from the authority's event ring), the running regens
## (their `until_turn` means something only against the authority's
## `turns_taken`) and the openings it holds (`OpeningComponent` is authority-only,
## RFC 0020 B3). The authority builds one small view per remote body and sends
## it to that body's owner alone, on change (D-AUTH, D-SELF).
##
## A flat sibling of `RunTaunt` and `RunArmed` under `arena.tscn`, reached as
## `arena.status_feed`, shaped like `RunTaunt`'s owner push: an owner-only RPC
## sent with `rpc_id` to one peer, never broadcast, and no synchronizer property
## added (the player's always-synced state is at its byte budget). The host's own
## body and every bare fixture read the same view live, through `view_of`.
##
## The view is presentation only. A client never acts on it, so a rejected,
## clamped or dropped field is silent: nothing here logs, audits or emits, and the
## RPC mode already makes the engine refuse a sender that is not the authority.
## `sanitise` bounds every field by constants both peers share, never by client
## state.

const POOLS := [LiveForms.POOL_HP, LiveForms.POOL_WILL]
## The most opening rows a received view keeps. More attackers than can stand
## around one body.
const MAX_OPENINGS := 16
## The longest `actor_id` a received opening row may name.
const MAX_ACTOR_ID_LENGTH := 256

## The send, as a seam: a suite records `(peer_id, view)` and forwards. Unset, a
## send is the owner-only RPC itself, as `RunArmed._sync` falls back.
var _send: Callable
## peer id -> the hash of the last view sent to it. Never sent over the wire.
var _sent: Dictionary = {}
## The last view this peer received for its own body, always well-formed.
var _received: Dictionary = empty_view()
## Instance id of the local body the guest last saw, 0 when none. A freed or
## replaced body takes its view with it (see `_track_local_body`).
var _received_body_id := 0


## What a body with no status reads as, and what a fresh client holds.
static func empty_view() -> Dictionary:
	return {
		"streak_verb": "",
		"streak": 0,
		"turns_taken": 0,
		"chains": [],
		"regens": [],
		"openings": [],
	}


## The live view of `actor`, built on the authority (or offline) in a fixed key
## order, so a repeat of the same state hashes the same.
static func view_of(actor: Actor) -> Dictionary:
	var view := empty_view()
	var momentum := actor.verb_momentum_component
	if momentum != null and not momentum.run_verb().is_empty() and momentum.run_length() > 0:
		view["streak_verb"] = momentum.run_verb()
		view["streak"] = momentum.run_length()
	view["turns_taken"] = actor.turns_taken
	view["chains"] = LiveForms.open_chains(actor)
	view["regens"] = LiveForms.running_regens(actor)
	var openings := actor.opening_component
	if openings != null:
		view["openings"] = openings.open_rows()
	return view


## The view `player`'s strip reads: live where this process is the authority or
## offline, else the one this peer received (the empty view before any arrives).
static func view_for(player: Actor) -> Dictionary:
	if not ActorAttributes.is_replica(player):
		return view_of(player)
	var arena := Arena.containing(player)
	if arena == null or arena.status_feed == null:
		return empty_view()
	return arena.status_feed.received_view()


## Bounds a received view. A non-Dictionary is `{}`, which the receiver ignores.
## Any Dictionary gives exactly the six keys, well-typed: a negative count is
## clamped, an unknown verb or pool or a wrong-typed field is dropped to its empty
## value, a bad list element is removed, and a list is truncated to its closed
## set. Pure and idempotent.
static func sanitise(view: Variant) -> Dictionary:
	if typeof(view) != TYPE_DICTIONARY:
		return {}
	var source: Dictionary = view
	var out := empty_view()
	var verb: Variant = source.get("streak_verb", "")
	var streak := maxi(0, _int_or(source.get("streak", 0), 0))
	if typeof(verb) == TYPE_STRING and VerbParams.VERB_IDS.has(verb) and streak > 0:
		out["streak_verb"] = verb
		out["streak"] = streak
	out["turns_taken"] = maxi(0, _int_or(source.get("turns_taken", 0), 0))
	out["chains"] = _chains(source.get("chains", []))
	out["regens"] = _regens(source.get("regens", []))
	out["openings"] = _openings(source.get("openings", []))
	return out


## The view this peer holds for its own body.
func received_view() -> Dictionary:
	return _received


## The authority's poll: one view per remote-owned body, sent to its owner only
## when its hash moved. Departed peers are pruned.
func _physics_process(_delta: float) -> void:
	var arena := _arena()
	if arena == null or not multiplayer.has_multiplayer_peer():
		return
	if not arena.is_multiplayer_authority():
		_track_local_body(arena)
		return
	var me := multiplayer.get_unique_id()
	var live := {}
	for child: Node in arena.actors.get_children():
		var player := child as PlayerActor
		if player == null or player.owner_peer_id == me:
			continue
		var peer := player.owner_peer_id
		if not arena.run_state._peer_is_connected(peer):
			continue
		live[peer] = true
		var view := view_of(player)
		var hashed := view.hash()
		if _sent.has(peer) and int(_sent[peer]) == hashed:
			continue
		_sent[peer] = hashed
		if _send.is_valid():
			_send.call(peer, view)
		else:
			_receive_status.rpc_id(peer, peer, view)
	for peer: Variant in _sent.keys():
		if not live.has(peer):
			_sent.erase(peer)


## The owner's half. The first guard is the late-join window (D-JOIN), as
## `RunTaunt._present_taunt_card` has it: no arena yet, no peer, or a view meant
## for another peer is ignored.
@rpc("authority", "call_remote", "reliable")
func _receive_status(target_peer_id: int, view: Variant) -> void:
	var arena := _arena()
	if (
		arena == null
		or not multiplayer.has_multiplayer_peer()
		or target_peer_id != multiplayer.get_unique_id()
	):
		return
	var clean := sanitise(view)
	if clean.is_empty():
		return
	_received = clean


## The guest's view belongs to the body it arrived for. When that body is freed or
## replaced, the cached view goes too, so the new body reads empty until the
## authority's next packet, never the predecessor's streak or regen.
func _track_local_body(arena: Arena) -> void:
	var body_id := _local_body_id(arena)
	if body_id != _received_body_id:
		_received = empty_view()
	_received_body_id = body_id


func _local_body_id(arena: Arena) -> int:
	var me := multiplayer.get_unique_id()
	for child: Node in arena.actors.get_children():
		var player := child as PlayerActor
		if player != null and player.owner_peer_id == me:
			return player.get_instance_id()
	return 0


static func _int_or(value: Variant, fallback: int) -> int:
	return int(value) if typeof(value) == TYPE_INT else fallback


static func _chains(value: Variant) -> Array:
	var rows: Array = []
	if typeof(value) != TYPE_ARRAY:
		return rows
	for element: Variant in value:
		if rows.size() >= TurnBasedCombat.TURN_ACTIONS.size():
			break
		if typeof(element) != TYPE_DICTIONARY:
			continue
		var row: Dictionary = element
		var from: Variant = row.get("from", "")
		var to: Variant = row.get("to", "")
		var left := _int_or(row.get("turns_left", 0), 0)
		if typeof(from) != TYPE_STRING or not VerbParams.VERB_IDS.has(from):
			continue
		if typeof(to) != TYPE_STRING or not TurnBasedCombat.TURN_ACTIONS.has(to) or left < 1:
			continue
		rows.append({"from": from, "to": to, "turns_left": left})
	return rows


static func _regens(value: Variant) -> Array:
	var rows: Array = []
	if typeof(value) != TYPE_ARRAY:
		return rows
	for element: Variant in value:
		if rows.size() >= StatModifiers.REGEN_TARGETS.size():
			break
		if typeof(element) != TYPE_DICTIONARY:
			continue
		var row: Dictionary = element
		var pool: Variant = row.get("pool", "")
		var left := _int_or(row.get("turns_left", 0), 0)
		if typeof(pool) != TYPE_STRING or not POOLS.has(pool) or left < 1:
			continue
		rows.append({"pool": pool, "turns_left": mini(left, ContractLoader.DURATION_TURNS_MAX)})
	return rows


static func _openings(value: Variant) -> Array:
	var rows: Array = []
	if typeof(value) != TYPE_ARRAY:
		return rows
	for element: Variant in value:
		if rows.size() >= MAX_OPENINGS:
			break
		if typeof(element) != TYPE_DICTIONARY:
			continue
		var row: Dictionary = element
		var id: Variant = row.get("actor_id", "")
		var left := _int_or(row.get("turns_left", 0), 0)
		if typeof(id) != TYPE_STRING or id.is_empty() or id.length() > MAX_ACTOR_ID_LENGTH:
			continue
		if left < 1:
			continue
		rows.append({"actor_id": id, "turns_left": mini(left, OpeningComponent.OPENING_TURNS)})
	return rows


func _arena() -> Arena:
	return get_parent() as Arena
