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

## Set once by `PlayerLocalSurfaces._attach_attention_line()`, from its own
## `verb_controller.social_params.observed_by_ttl_ms` — read there rather than
## here so this node never reaches three hops into `owner_actor`'s
## composition just to learn a config value it could be handed directly.
var ttl_ms := 0

## `Actor.observed_by`'s raw value is a deadline in the *authority's* clock,
## which this client cannot compare against its own `Time.get_ticks_msec()`
## and get a real 20s window out of — the two processes have been running for
## unrelated lengths of time (see `Actor.observed_by`). So this line keeps its
## own local deadline per observed peer instead, via `LocalDeadlineTracker`
## (shared with `TeachPrompt._is_standing_broken()`), and only reads the
## replicated raw value to notice *that* a fresh observe landed.
var _reveal_tracker := LocalDeadlineTracker.new()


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
		var target := _attention_target_of(other)
		if target == null:
			continue
		var from := other.global_position
		segments.append({"from": from, "to": _clipped_endpoint(from, target.global_position)})
	return segments


## The peer `other` is attending to, or null. `attention_id` is what replicates;
## this is where the string turns back into a body. It lives here rather than on
## `Actor` because this line is the only thing that ever asks — a reading belongs
## to whatever draws it.
func _attention_target_of(other: Actor) -> Actor:
	if other.attention_id.is_empty():
		return null
	for peer in other.peers():
		var candidate: Actor = peer
		if candidate.actor_id == other.attention_id:
			return candidate
	return null


func _draw() -> void:
	for segment in visible_segments():
		var from: Vector2 = segment["from"]
		var to: Vector2 = segment["to"]
		draw_line(to_local(from), to_local(to), LINE_COLOR, LINE_WIDTH_PX)


## True while this client's own reveal window for `other` having marked
## `observer_id` is still running. See `LocalDeadlineTracker.mark()` for how a
## change in the replicated raw deadline (re)starts the local countdown. The
## ttl itself is not a network value: `SocialParams` is a preloaded default
## resource, so every peer already agrees on it without a clock-sync handshake.
func _is_revealed(other: Actor, observer_id: String) -> bool:
	var raw := int(other.observed_by.get(observer_id, 0))
	_reveal_tracker.mark(other.actor_id, raw, ttl_ms)
	return _reveal_tracker.is_active(other.actor_id)


## Shortens the line without bending it: past four tiles the endpoint slides
## back along the true direction, so a clipped line still points at its target.
func _clipped_endpoint(from: Vector2, to: Vector2) -> Vector2:
	var reach := Arena.TILE_PX * CLIP_TILES
	var span := to - from
	if span.length() <= reach:
		return to
	return from + span.normalized() * reach
