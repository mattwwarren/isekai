class_name FloorTrigger
extends Area2D

const STAIR_MARKER_WIDTH := 96.0
const STAIR_MARKER_HEIGHT := 64.0
const STAIR_STEP_COUNT := 5
const STAIR_MARKER_NAME := "StairMarker"
const PLATE_NAME := "Plate"
const TITLE_NAME := "Title"
const SUBTITLE_NAME := "Subtitle"
## Tuning constant, not contract (#1202): how far a body's centre may sit from a
## trigger's centre and still count as on it when the deferred touch runs. Trigger
## half (16) plus body half (12) is 28 per axis, a corner reach of about 39.6; 48
## leaves headroom for a step of drift before the deferred run.
const TOUCH_REACH_PX := Arena.TILE_PX * 1.5

## The scaffolding `Checkpoint` and `Stairs` share: one tile of trigger, built in
## code, and a body-entered hop onto the next frame. Neither is authored as a
## `.tscn` — an `Area2D` with one collision shape and no exported knobs is
## ceremony as a scene file — and both are built under the floor's own root, so
## they are torn down with the floor rather than accumulating one stale set per
## descent.
##
## Each trigger the player has to find also draws a landmark the same way: an
## accent frame and dark plate (`_build_marker_backplate`), a glyph of its own,
## then a title and subtitle (`_build_marker_labels`). The stairs' glyph is
## `_build_stair_marker`'s stepped bars; the checkpoint draws its own.
## `_ready` builds none of it — a subclass that has no landmark, like `Body` or
## `RunEventTrigger`, simply never calls a builder.
##
## What a touch *means* is the subclass's, and only that: what it decides, what
## authority it needs, and what it writes.


func _ready() -> void:
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2(Arena.TILE_PX, Arena.TILE_PX)
	shape.shape = box
	add_child(shape)
	# Actor bodies use their own collision bit, so triggers must listen for it
	# explicitly rather than relying on Area2D's wall-only default.
	collision_mask = PhysicsLayers.ACTOR_AND_WALL
	body_entered.connect(_on_body_entered)


## A trigger that moves the run needs a readable landmark as well as a collision
## box. The floor is built from flat colour blocks, so a high-contrast plate and
## stepped bars make the descent visible without an asset that can drift from the
## generated geometry. Subclasses choose the direction and copy.
func _build_stair_marker(
	title: String, subtitle: String, accent: Color, narrows_downward: bool
) -> void:
	_build_marker_backplate(STAIR_MARKER_NAME, accent)

	for index in STAIR_STEP_COUNT:
		var progress := float(index) / float(STAIR_STEP_COUNT - 1)
		var width := lerpf(72.0, 40.0, progress if narrows_downward else 1.0 - progress)
		var step := ColorRect.new()
		step.name = "Step%d" % index
		step.position = Vector2(-width * 0.5, -22.0 + index * 10.0)
		step.size = Vector2(width, 6.0)
		step.color = accent
		step.mouse_filter = Control.MOUSE_FILTER_IGNORE
		add_child(step)

	_build_marker_labels(title, subtitle, accent)


## The landmark's first half, shared by every trigger that draws one: an accent
## frame named `frame_name` and the dark plate inside it. A subclass draws its own
## glyph on the plate between this and `_build_marker_labels`, because draw order
## is child order.
func _build_marker_backplate(frame_name: String, accent: Color) -> void:
	var frame := ColorRect.new()
	frame.name = frame_name
	frame.position = Vector2(-STAIR_MARKER_WIDTH * 0.5 - 3.0, -STAIR_MARKER_HEIGHT * 0.5 - 3.0)
	frame.size = Vector2(STAIR_MARKER_WIDTH + 6.0, STAIR_MARKER_HEIGHT + 6.0)
	var frame_color := accent
	frame_color.a = 0.9
	frame.color = frame_color
	frame.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(frame)

	var plate := ColorRect.new()
	plate.name = PLATE_NAME
	plate.position = Vector2(-STAIR_MARKER_WIDTH * 0.5, -STAIR_MARKER_HEIGHT * 0.5)
	plate.size = Vector2(STAIR_MARKER_WIDTH, STAIR_MARKER_HEIGHT)
	plate.color = UITokens.GROUND_DEEP
	plate.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(plate)


## The landmark's second half: the white title above the plate and the accent
## subtitle hanging below it. Added last so the copy paints over the glyph.
func _build_marker_labels(title: String, subtitle: String, accent: Color) -> void:
	var title_label := Label.new()
	title_label.name = TITLE_NAME
	title_label.position = Vector2(-110.0, -57.0)
	title_label.size = Vector2(220.0, 20.0)
	title_label.text = title
	title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title_label.add_theme_font_size_override("font_size", UITokens.FONT_BODY)
	title_label.add_theme_color_override("font_color", UITokens.INK)
	title_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(title_label)

	var subtitle_label := Label.new()
	subtitle_label.name = SUBTITLE_NAME
	subtitle_label.position = Vector2(-130.0, 34.0)
	subtitle_label.size = Vector2(260.0, 18.0)
	subtitle_label.text = subtitle
	subtitle_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	subtitle_label.add_theme_font_size_override("font_size", UITokens.FONT_CAPTION)
	subtitle_label.add_theme_color_override("font_color", accent)
	subtitle_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(subtitle_label)


## Overridden by every subclass. Public and physics-free so a suite decides when
## the check runs, the same split `EnemySquare.tick()` and
## `Arena.evaluate_floor_clear()` already use. Returns whether the touch actually
## did anything, which is not the same as whether a body arrived.
func touch(_body: Node2D) -> bool:
	return false


## Deferred, not direct: `body_entered` arrives mid-physics-flush, and a touch
## that lands reaches sideways into the arena's own state — descent rebuilds the
## whole floor subtree, including the trigger being touched. Changing the tree
## inside the flush is what Godot refuses outright. A touch whose body has left the
## trigger, or whose trigger has left the tree, by the time the deferred call runs
## is dropped (#1202); every subclass shares this path.
func _on_body_entered(body: Node2D) -> void:
	_touch_if_body_still_on_trigger.call_deferred(body)


## Runs the deferred touch only while the body still stands on this trigger. A
## placement or re-pin between `body_entered` and the deferred call can move the body
## away, and the touch must not then act on it. Reads the body's position, not
## `Area2D.overlaps_body`, which reflects the last physics step and stays true after a
## re-pin. `touch` itself is unchanged and stays direct-callable.
func _touch_if_body_still_on_trigger(body: Node2D) -> void:
	if not is_inside_tree() or not is_instance_valid(body) or not body.is_inside_tree():
		return
	if body.global_position.distance_to(global_position) > TOUCH_REACH_PX:
		return
	touch(body)
