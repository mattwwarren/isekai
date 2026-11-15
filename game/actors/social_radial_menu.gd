class_name SocialRadialMenu
extends Node2D

## The social radial's face. While `social_menu` is held, four labelled wedges
## sit around the player in the will hue and the aimed one draws opaque
## against the rest — so which verb a release will spend is readable off the
## screen rather than off a key you have to remember.
##
## Attached in code under the owning `PlayerActor` and only there, never baked
## into `player_actor.tscn`: that scene replicates to every peer, so a menu in it
## would ride each remote copy and show the whole table what one player is about
## to say. Same mechanism, and same reason, as the camera and the attention line
## beside it.
##
## Split into pure queries and `_draw()` for the same reason `AttentionLine` and
## `WindupPreview` are: a headless run has no viewport to read a drawing back
## out of.

## Enough points that a quarter-turn wedge reads as a slice rather than a fan.
const WEDGE_POINTS := 12
## Leaves a visible gap between neighbouring wedges, so four slices read as four
## rather than as a disc.
const WEDGE_SPAN := PI * 0.4
const LABEL_FONT_SIZE := 10
## How far past the wedge's own radius the label sits.
const LABEL_MARGIN_PX := 6.0

var owner_player: PlayerActor = null


func _ready() -> void:
	# World space, so the wedges are drawn around the body's own position rather
	# than through the player's transform twice.
	top_level = true


func _process(_delta: float) -> void:
	queue_redraw()


func is_visible_now() -> bool:
	return owner_player != null and owner_player.social_aim.is_menu_visible()


func aimed_wedge() -> String:
	return "" if owner_player == null else owner_player.social_aim.aimed_wedge()


func _draw() -> void:
	if not is_visible_now():
		return
	var params := owner_player.feedback_params
	var center := to_local(owner_player.global_position)
	var aimed := aimed_wedge()
	var font := ThemeDB.fallback_font
	for verb: String in PlayerSocialAim.WEDGE_ANGLES:
		var angle: float = PlayerSocialAim.WEDGE_ANGLES[verb]
		var color := wedge_color(verb == aimed)
		_draw_wedge(center, angle, params.social_wedge_radius_px, color)
		_draw_label(font, center, angle, params.social_wedge_radius_px, verb, color)


## The colour a wedge draws in: the will hue, opaque while aimed and dimmed otherwise (RFC 0018
## H4). The gap between opaque and dimmed *is* the selection reading, so it is the alpha that
## carries it rather than a second highlight colour. The four wedges are told apart by position
## and by the verb label `_draw_label` writes.
func wedge_color(aimed: bool) -> Color:
	var color := UITokens.POOL_WILL
	color.a = 1.0 if aimed else owner_player.feedback_params.social_wedge_dim_alpha
	return color


func _draw_wedge(center: Vector2, angle: float, radius: float, color: Color) -> void:
	var points := PackedVector2Array([center])
	for step in WEDGE_POINTS + 1:
		var along := angle - WEDGE_SPAN * 0.5 + WEDGE_SPAN * step / float(WEDGE_POINTS)
		points.append(center + Vector2.from_angle(along) * radius)
	draw_colored_polygon(points, color)


## Centred on the wedge it names: `draw_string` anchors on the text's baseline
## and left edge, so the measured width and ascent come back out of the position.
func _draw_label(
	font: Font, center: Vector2, angle: float, radius: float, verb: String, color: Color
) -> void:
	var size := font.get_string_size(verb, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE)
	var at := center + Vector2.from_angle(angle) * (radius + LABEL_MARGIN_PX)
	at -= Vector2(size.x * 0.5, -font.get_ascent(LABEL_FONT_SIZE) * 0.5)
	draw_string(font, at, verb, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE, color)
