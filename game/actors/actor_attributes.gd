class_name ActorAttributes
extends RefCounted

## The accessors for a body's one attribute store, `Actor.attributes` (D-ATTR,
## RFC 0012 B2). The refresh frame's `attributes` object is the absolute writer:
## the authority replaces the store with it whole. A level-up delta writes the
## same dictionary through `bump`, so the next frame overwrites it, and there is
## never a second copy of `wis` to disagree with.
##
## `is_replica` is where a write learns it is running on a client's copy of a
## server-owned body, and must leave the replicated fields to the next sync.
##
## Static because `Actor` and `PlayerActor` are at gdlint's public-method
## ceiling, and because the store must stay a plain Dictionary the body's
## synchronizer can carry. Every write here builds a new dictionary rather than
## editing the old one in place, the convention `VerbController.verb_modifiers`
## follows: a `MultiplayerSynchronizer` watches the property, not the Dictionary
## behind it.
##
## A key the store does not hold reads `NEUTRAL`. A hostile's or boss's store
## is filled only from its floor document's block (`apply_spawn_block`, RFC 0012
## B3), so a floor without one leaves it empty, and a level-up before any frame
## leaves a store holding one key, so nothing may read `is_empty()` or `size()`
## as "the oracle has spoken".

## The attribute an unnamed body holds. The mirror of
## `oracle/isekai_oracle/balance/stats.py`'s `NEUTRAL_ATTRIBUTE_VALUE`, a D-SPLIT
## parity requirement pinned against the gap vectors by `test_gap_curve.gd`.
const NEUTRAL := 50.0

## The six keys its contract validator requires.
const DEX := "dex"
const STR := "str"
const WIS := "wis"
const CHA := "cha"
const CON := "con"
const LCK := "lck"
const ATTRIBUTE_KEYS := [DEX, STR, WIS, CHA, CON, LCK]
const ATTRIBUTES_KEY: String = ContractFloorChecks.STAT_BLOCK_KEYS[0]
const RESIST_KEY: String = ContractFloorChecks.STAT_BLOCK_KEYS[1]


## `key`'s value in `store`, or `NEUTRAL` when the store does not hold it.
static func value(store: Dictionary, key: String) -> float:
	return float(store.get(key, NEUTRAL))


## A copy of `store` with `key` set to `number`; `store` itself is untouched.
static func with_value(store: Dictionary, key: String, number: float) -> Dictionary:
	var copy := store.duplicate()
	copy[key] = number
	return copy


## Whether `actor` is a connected client's copy of a body the server owns: in a
## tree whose multiplayer API holds a peer that is not the server. A client's
## copy of a replicated field arrives only by replication (D-AUTH), and its run
## snapshot re-applies every level-up and scar it has not yet seen, so a write
## there would land a second time on top of the server's. Offline, on the
## server, and on a body outside any tree (no multiplayer API at all), it is
## false and the write goes through.
##
## The raw `has_multiplayer_peer()` rather than `Actor`'s connection-checked
## helper: a client peer that is closing only ever causes a skip.
##
## Guarded callers: `bump`, and `RunState`'s scar cut and `"survival"` arm in
## `_apply_upgrade_delta`. That `match` has no wildcard arm, so a replica's
## skipped `"survival"` is a silent no-op; a future default arm would catch it.
static func is_replica(actor: Actor) -> bool:
	if not actor.is_inside_tree():
		return false
	var api := actor.multiplayer
	return api.has_multiplayer_peer() and not api.is_server()


## Writes a floor document's stat block onto the body it spawned (RFC 0012 B3).
## `carrier` is the hostile spawn or boss dictionary. Its `attributes` replace
## the store whole, as floats, and its `resist` replaces `Actor.resist`; a key
## the carrier does not hold writes nothing, so a floor without a block leaves
## `{}` and `{}` exactly as before. Called on the authority by `Arena` and
## `FloorSpawner` after the spawn returns, never gated: a block a document
## carries is always applied. A null actor and a replica (`is_replica`) are
## no-ops, the value reaching a client by replication (D-AUTH). Emits no event
## and logs nothing: the block reaches peers and the oracle by replication.
static func apply_spawn_block(actor: Actor, carrier: Dictionary) -> void:
	if actor == null or is_replica(actor):
		return
	if carrier.has(ATTRIBUTES_KEY):
		var block: Dictionary = carrier[ATTRIBUTES_KEY]
		var store := {}
		for key: String in ATTRIBUTE_KEYS:
			if block.has(key):
				store[key] = float(block[key])
		actor.attributes = store
	if carrier.has(RESIST_KEY):
		var resist := {}
		var table: Dictionary = carrier[RESIST_KEY]
		for damage_type: String in table:
			resist[damage_type] = float(table[damage_type])
		actor.resist = resist


## Adds `delta` to `actor`'s `key`, on every process but a connected client's
## replica (`is_replica`): its copy of the store arrives by replication.
static func bump(actor: Actor, key: String, delta: float) -> void:
	if not is_replica(actor):
		actor.attributes = with_value(actor.attributes, key, value(actor.attributes, key) + delta)
