class_name DeathOverlay
extends Control

## The death beat's own screen (#83): the dim, the words, and nothing else. A
## death that held the player still for a second and a half without changing a
## pixel read as a dropped input rather than as dying.
##
## Attached at runtime under the local player alone, the same way every local
## screen and the camera are and for the same reason: a full-screen dim riding
## every replicated copy would grey out the whole table when one player falls.
## Unlike those screens it never takes input — the beat is something that
## happens to the player, not something they answer — so its `mouse_filter` is
## IGNORE.

## How dark the world goes, and over how long. Both transcribed from the ticket:
## "the viewport dims to about 60 percent" over "the first 300 ms".
const DIM_ALPHA := 0.6
const FADE_MS := 300
const TITLE_TEXT := "You died"
const TITLE_OFFSET_Y_PX := -60.0
const FLOOR_LABEL_OFFSET_Y_PX := 8.0
## A label's band is a multiple of its own font size, so the two stay spaced
## apart when either size changes.
const LABEL_HEIGHT_FACTOR := 1.4

var _backdrop: ColorRect = null
var _title: Label = null
var _floor_label: Label = null
var _tween: Tween = null


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	# Sized against the viewport by hand rather than by anchors: this Control's
	# parent is a bare `CanvasLayer`, which supplies no rect for an anchor to
	# resolve against, so a FULL_RECT preset here leaves it 0x0 and the dim
	# covers nothing. The children below anchor normally once this one has a
	# size. Re-fitted on resize so the dim still covers a resized window.
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)

	_backdrop = ColorRect.new()
	_backdrop.name = "Backdrop"
	# Starts clear: the same backdrop as `UITokens.BACKDROP`, faded to alpha 0.
	var clear := UITokens.BACKDROP
	clear.a = 0.0
	_backdrop.color = clear
	_backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(_backdrop)

	_title = _build_label("Title", TITLE_TEXT, TITLE_OFFSET_Y_PX, UITokens.FONT_DISPLAY)
	_floor_label = _build_label("FloorLabel", "", FLOOR_LABEL_OFFSET_Y_PX, UITokens.FONT_HEADING)


## Opens the beat on the floor the death happened on, named when it has a name
## (RFC 0010 B2). Idempotent by way of the tween being rebuilt: a second call
## while the first ramp is still running re-aims it rather than stacking two of
## them on the same properties.
func show_death(floor_index: int, floor_name := "") -> void:
	if _floor_label != null:
		_floor_label.text = FloorState.with_name("floor %d" % floor_index, floor_name)
	visible = true
	_ramp_to(DIM_ALPHA, 1.0)


## The lift after the cut to the respawn point. Left visible until the ramp
## finishes, so the last frame of the fade is a fade rather than a snap.
func lift() -> void:
	if not visible:
		return
	_ramp_to(0.0, 0.0)
	_tween.finished.connect(_hide)


func dim_alpha() -> float:
	return 0.0 if _backdrop == null else _backdrop.color.a


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size


func _ramp_to(backdrop_alpha: float, label_alpha: float) -> void:
	if _tween != null and _tween.is_valid():
		_tween.kill()
	var span := FADE_MS / 1000.0
	_tween = create_tween().set_parallel(true)
	_tween.tween_property(_backdrop, "color:a", backdrop_alpha, span)
	_tween.tween_property(_title, "modulate:a", label_alpha, span)
	_tween.tween_property(_floor_label, "modulate:a", label_alpha, span)


func _hide() -> void:
	visible = false


## Anchored full-width at the viewport's middle and centred inside that band,
## rather than placed at a measured position: the words have to stay in the
## middle of whatever viewport they are drawn into. The anchors are written out
## rather than taken from a preset because `set_anchors_preset` recomputes the
## offsets from the node's current rect, and these labels are built before this
## overlay's own `CanvasLayer` has entered the tree and been given a size.
func _build_label(node_name: String, text: String, offset_y_px: float, font_size_px: int) -> Label:
	var label := Label.new()
	label.name = node_name
	label.text = text
	label.modulate.a = 0.0
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", font_size_px)
	label.anchor_left = 0.0
	label.anchor_right = 1.0
	label.anchor_top = 0.5
	label.anchor_bottom = 0.5
	label.offset_left = 0.0
	label.offset_right = 0.0
	label.offset_top = offset_y_px
	label.offset_bottom = offset_y_px + font_size_px * LABEL_HEIGHT_FACTOR
	add_child(label)
	return label
