class_name WindupPreview
extends Node2D

## The wind-up read, drawn around the enemy that owns it: a red outline tracing
## the squashed silhouette, plus a faint preview of the shape the attack will
## take — an arc for a sweep, a line for a swing. Playtest round 1 read the
## telegraph bar as a sliver, and jump and crouch each only answer one shape, so
## which one is coming has to be legible from the square rather than from a bar.
##
## Split into pure queries and `_draw()` for the same reason `AttentionLine` is:
## a headless run has no viewport to read a drawing back out of.

const RankLook := preload("res://ui/rank_look.gd")
const KIND_NONE := ""
const KIND_ARC := "arc"
const KIND_LINE := "line"

## Enough segments that a 90 degree arc reads as a curve rather than a fan.
const ARC_POINTS := 24
const PREVIEW_WIDTH_PX := 2.0
## The big blow's own tell (RFC 0021 B2): apart from the ordinary one in shape and colour.
const BIG_BLOW_COLOR := Color("8e44ad")
const BIG_BLOW_WIDTH_PX := 3.0

var owner_enemy: EnemySquare = null


func _ready() -> void:
	# World space, so the preview is drawn in the same coordinates
	# `windup_outline_rect()` already reports rather than through the owner's
	# transform twice.
	top_level = true


func _process(_delta: float) -> void:
	queue_redraw()


## "arc", "line", or "" while there is no tell to preview. `next_shape` holds
## the *upcoming* shape for the whole TELEGRAPH state — it only toggles once an
## attack has resolved — so it is the honest source for which preview to draw.
func preview_kind() -> String:
	if owner_enemy == null or owner_enemy.state != EnemySquare.State.TELEGRAPH:
		return KIND_NONE
	match owner_enemy.next_shape:
		Attack.SHAPE_SWEEP:
			return KIND_ARC
		Attack.SHAPE_SWING:
			return KIND_LINE
		_:
			return KIND_NONE


func outline_width_px() -> float:
	return 0.0 if owner_enemy == null else owner_enemy.windup_outline_width_px()


## Where the swing is aimed. A square with nothing to aim at still has to draw
## somewhere rather than collapsing the preview to a point.
func facing_direction() -> Vector2:
	if owner_enemy == null or owner_enemy.attack_target == null:
		return Vector2.RIGHT
	var toward := owner_enemy.attack_target.global_position - owner_enemy.global_position
	return Vector2.RIGHT if toward.is_zero_approx() else toward.normalized()


## How far the previewed swing actually reaches. Every range in the verb table
## is measured edge to edge (`Actor.edge_distance_to`), so a preview drawn from
## the body's centre has to add back the half-extent that check discounts, or it
## promises a shorter attack than the one that lands.
func preview_radius_px() -> float:
	if owner_enemy == null:
		return 0.0
	return owner_enemy.strike_reach_px() + owner_enemy.half_extent()


## The big blow's tell, a closed diamond around the body as drawn, or empty while there is none.
## Reads only replicated values, so it is the same on every peer; the ordinary tell above
## lives on the authority.
func big_blow_points() -> PackedVector2Array:
	if owner_enemy == null or not owner_enemy.big_blow_tell or owner_enemy.hp <= 0.0:
		return PackedVector2Array()
	var center := to_local(owner_enemy.global_position)
	var radius := RankLook.diamond_radius_of(owner_enemy)
	var points := PackedVector2Array()
	for direction: Vector2 in [Vector2.UP, Vector2.RIGHT, Vector2.DOWN, Vector2.LEFT, Vector2.UP]:
		points.append(center + direction * radius)
	return points


func _draw() -> void:
	if owner_enemy == null:
		return
	var params := owner_enemy.feedback_params
	var width := outline_width_px()
	if width > 0.0:
		var rect := owner_enemy.windup_outline_rect()
		draw_rect(
			Rect2(to_local(rect.position), rect.size), params.windup_outline_color, false, width
		)
	var diamond := big_blow_points()
	for index: int in range(1, diamond.size()):
		draw_line(diamond[index - 1], diamond[index], BIG_BLOW_COLOR, BIG_BLOW_WIDTH_PX)
	var kind := preview_kind()
	if kind == KIND_NONE:
		return
	var faint := Color(params.windup_outline_color, params.windup_preview_alpha)
	var center := to_local(owner_enemy.global_position)
	var facing := facing_direction()
	var radius := preview_radius_px()
	if kind == KIND_ARC:
		var half_span := deg_to_rad(params.windup_arc_degrees) * 0.5
		var mid := facing.angle()
		draw_arc(
			center, radius, mid - half_span, mid + half_span, ARC_POINTS, faint, PREVIEW_WIDTH_PX
		)
		return
	draw_line(center, center + facing * radius, faint, PREVIEW_WIDTH_PX)
