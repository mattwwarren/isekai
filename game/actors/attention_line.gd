class_name AttentionLine
extends Node2D

## Observe's payoff. While a square's own local reveal window for this player
## is running, a line runs from it toward whatever it is attending to — so
## what a social read bought is on screen rather than in a field nobody can
## see.
##
## Attached in code under the owning `PlayerActor` and only there, never baked
## into `player_actor.tscn`: that scene replicates to every peer, so a line in
## it would ride each remote copy and show every player what everyone else has
## observed. Same mechanism, and same reason, as the local camera beside it.

## Warm, so the line reads apart from the hostile reds and friendly greens the
## bodies already use. No acceptance bullet pins the colour.
const LINE_COLOR := Color(0.9, 0.85, 0.3, 0.85)
const LINE_WIDTH_PX := 1.0
## D-SOCIAL's "clipped to 4 tiles": far enough to say who, short enough that the
## reveal stays a read of the room rather than a map of it.
const CLIP_TILES := 4.0

var owner_actor: PlayerActor = null

## Set once by `PlayerActor._attach_attention_line()`, from its own
## `verb_controller.social_params.observed_by_ttl_ms` — read there rather than
## here so this node never reaches three hops into `owner_actor`'s
## composition just to learn a config value it could be handed directly.
var ttl_ms := 0

## `Actor.observed_by`'s raw value is a deadline in the *authority's* clock,
## which this client cannot compare against its own `Time.get_ticks_msec()`
## and get a real 20s window out of — the two processes have been running for
## unrelated lengths of time (see `Actor.observed_by`). So this line keeps its
## own local deadline per observed peer instead, keyed by actor id, and only
## reads the replicated raw value to notice *that* a fresh observe landed.
var _reveal_raw_seen: Dictionary = {}
var _reveal_until_ms: Dictionary = {}


func _ready() -> void:
	# World space, so the line runs between two *other* bodies' positions rather
	# than being dragged around by the observing player's own transform.
	top_level = true


func _process(_delta: float) -> void:
	queue_redraw()


## The query the suite drives: every observed peer that is attending to
## something, as an already-clipped from/to pair. Kept apart from `_draw()` for
## the same reason `EnemySquare.telegraph_progress()` is — a headless run has no
## viewport to read a line back out of. Not side-effect-free: reading it
## advances each peer's local reveal countdown (`_is_revealed`), which is fine
## since `_process` already calls it every frame.
func visible_segments() -> Array[Dictionary]:
	var segments: Array[Dictionary] = []
	if owner_actor == null:
		return segments
	for peer in owner_actor.peers():
		var other: Actor = peer
		if not _is_revealed(other, owner_actor.actor_id):
			continue
		var target := other.resolve_attention_target()
		if target == null:
			continue
		var from := other.global_position
		segments.append({"from": from, "to": _clipped_endpoint(from, target.global_position)})
	return segments


func _draw() -> void:
	for segment in visible_segments():
		var from: Vector2 = segment["from"]
		var to: Vector2 = segment["to"]
		draw_line(to_local(from), to_local(to), LINE_COLOR, LINE_WIDTH_PX)


## True while this client's own reveal window for `other` having marked
## `observer_id` is still running. Treats any change in the replicated raw
## deadline as a fresh mark and (re)starts a local countdown of the same
## duration, rather than comparing the raw value — the authority's clock — to
## this process's own. The ttl itself is not a network value: `SocialParams`
## is a preloaded default resource, so every peer already agrees on it without
## a clock-sync handshake.
func _is_revealed(other: Actor, observer_id: String) -> bool:
	var raw := int(other.observed_by.get(observer_id, 0))
	if raw == 0:
		_reveal_raw_seen.erase(other.actor_id)
		_reveal_until_ms.erase(other.actor_id)
		return false
	if _reveal_raw_seen.get(other.actor_id) != raw:
		_reveal_raw_seen[other.actor_id] = raw
		_reveal_until_ms[other.actor_id] = Time.get_ticks_msec() + ttl_ms
	return Time.get_ticks_msec() < int(_reveal_until_ms.get(other.actor_id, 0))


## Shortens the line without bending it: past four tiles the endpoint slides
## back along the true direction, so a clipped line still points at its target.
func _clipped_endpoint(from: Vector2, to: Vector2) -> Vector2:
	var reach := Arena.TILE_PX * CLIP_TILES
	var span := to - from
	if span.length() <= reach:
		return to
	return from + span.normalized() * reach
