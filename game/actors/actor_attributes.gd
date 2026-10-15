class_name ActorAttributes
extends RefCounted

## The accessors for a body's one attribute store, `Actor.attributes` (D-ATTR,
## RFC 0012 B2). The refresh frame's `attributes` object is the absolute writer:
## the authority replaces the store with it whole. A level-up delta writes the
## same dictionary through `bump`, so the next frame overwrites it, and there is
## never a second copy of `wis` to disagree with.
##
## Static because `Actor` and `PlayerActor` are at gdlint's public-method
## ceiling, and because the store must stay a plain Dictionary the body's
## synchronizer can carry. Every write here builds a new dictionary rather than
## editing the old one in place, the convention `VerbController.verb_modifiers`
## follows: a `MultiplayerSynchronizer` watches the property, not the Dictionary
## behind it.
##
## A key the store does not hold reads `NEUTRAL`. A hostile's store stays empty
## until RFC 0012 B3 fills it, and a level-up before any frame leaves a store
## holding one key, so nothing may read `is_empty()` or `size()` as "the oracle
## has spoken".

## The attribute an unnamed body holds. The mirror of
## `oracle/isekai_oracle/balance/stats.py`'s `NEUTRAL_ATTRIBUTE_VALUE`, a D-SPLIT
## parity requirement pinned against the gap vectors by `test_gap_curve.gd`.
const NEUTRAL := 50.0

## The refresh payload field and the six keys its contract validator requires.
const ATTRIBUTES_FIELD := "attributes"
const DEX := "dex"
const STR := "str"
const WIS := "wis"
const CHA := "cha"
const CON := "con"
const LCK := "lck"
const ATTRIBUTE_KEYS := [DEX, STR, WIS, CHA, CON, LCK]


## `key`'s value in `store`, or `NEUTRAL` when the store does not hold it.
static func value(store: Dictionary, key: String) -> float:
	return float(store.get(key, NEUTRAL))


## A copy of `store` with `key` set to `number`; `store` itself is untouched.
static func with_value(store: Dictionary, key: String, number: float) -> Dictionary:
	var copy := store.duplicate()
	copy[key] = number
	return copy


## Adds `delta` to `actor`'s `key`, on every process but a connected client.
## A client's copy of the store arrives only by replication (D-AUTH): its run
## snapshot re-applies every level-up it has not yet seen, so applying the delta
## there would add it a second time on top of the server's. Offline, on the
## server, and on a body outside any tree (no multiplayer API at all), it writes.
## The raw `has_multiplayer_peer()` rather than `Actor`'s connection-checked
## helper: a client peer that is closing only ever causes a skip.
static func bump(actor: Actor, key: String, delta: float) -> void:
	if actor.is_inside_tree():
		var api := actor.multiplayer
		if api.has_multiplayer_peer() and not api.is_server():
			return
	actor.attributes = with_value(actor.attributes, key, value(actor.attributes, key) + delta)
