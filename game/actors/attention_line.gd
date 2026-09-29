class_name AttentionLine
extends Node2D

## Observe's payoff. While a square's reveal for this player is running, a line
## runs from it toward whatever it is attending to — so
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


func _ready() -> void:
	# World space, so the line runs between two *other* bodies' positions rather
	# than being dragged around by the observing player's own transform.
	top_level = true


func _process(_delta: float) -> void:
	queue_redraw()


## The query the suite drives: every observed peer that is attending to
## something, as an already-clipped from/to pair. Kept apart from `_draw()` for
## the same reason `EnemySquare.telegraph_progress()` is — a headless run has no
## viewport to read a line back out of.
func visible_segments() -> Array[Dictionary]:
	var segments: Array[Dictionary] = []
	if owner_actor == null:
		return segments
	for peer in owner_actor.peers():
		var other: Actor = peer
		if not _is_revealed(other, owner_actor.actor_id):
			continue
		var target := other._attention_target()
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


## True while `other`'s mark for `observer_id` is still ahead of the run clock.
## `observed_by` and the clock both replicate from the authority, so this
## client reads the same deadline against the same tick the authority stamped
## it on (`Actor.is_observed_by`).
func _is_revealed(other: Actor, observer_id: String) -> bool:
	return other.is_observed_by(observer_id)


## Shortens the line without bending it: past four tiles the endpoint slides
## back along the true direction, so a clipped line still points at its target.
func _clipped_endpoint(from: Vector2, to: Vector2) -> Vector2:
	var reach := Arena.TILE_PX * CLIP_TILES
	var span := to - from
	if span.length() <= reach:
		return to
	return from + span.normalized() * reach
