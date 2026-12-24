class_name StrikeTargetMarker
extends Node2D

## A ring on the body the local player's strike would hit (#1044). Hostile is a
## brightened hostile red, neutral a distinct amber, so the two read apart at a
## glance. Attached in code under the owning `PlayerActor` and only there, never
## baked into `player_actor.tscn`: that scene replicates to every peer, and a
## ring in it would show every player what everyone else is aiming at.

const RankLook := preload("res://ui/rank_look.gd")
const NODE_NAME := "StrikeTargetMarker"
## Above the bodies, as `BreakMarker` does, so the ring is not hidden by its body.
const DRAW_LAYER := 1
const HOSTILE_COLOR := Color(0.9, 0.42, 0.46, 0.95)
const NEUTRAL_COLOR := Color(0.95, 0.72, 0.2, 0.95)
const RING_PADDING_PX := 5.0
const RING_WIDTH_PX := 2.0
const RING_POINTS := 24

var owner_player: PlayerActor = null


func _ready() -> void:
	# World space: the ring follows the target, not the player's own transform.
	top_level = true
	z_index = DRAW_LAYER


func _process(_delta: float) -> void:
	queue_redraw()


## The body the strike would hit now, or null when there is no owner or
## nothing in reach.
func current_target() -> Actor:
	if owner_player == null:
		return null
	return StrikeAim.aimed(owner_player)


func marker_color() -> Color:
	var target := current_target()
	if target == null or StrikeAim.is_hostile(owner_player, target):
		return HOSTILE_COLOR
	return NEUTRAL_COLOR


## Clear of the target as it is drawn, which a rank makes larger than its collision box
## (RFC 0021 B4); 0 with nothing to mark.
func ring_radius_px() -> float:
	var target := current_target()
	return 0.0 if target == null else RankLook.half_extent_of(target) + RING_PADDING_PX


func _draw() -> void:
	var target := current_target()
	if target == null:
		return
	draw_arc(
		to_local(target.global_position),
		ring_radius_px(),
		0.0,
		TAU,
		RING_POINTS,
		marker_color(),
		RING_WIDTH_PX
	)
