class_name CutsceneControls
extends Control

## The game's own controls over a cutscene card (#1170): the Next button, the
## "hold to skip" hint or Skip button, and the ring that fills while it is held.
## They are game UI, not card text (D-CARD: the world speaks on the card, the game
## speaks on the screen), so they live here and not in `IntroSequence`, whose one
## label carries the world's words in the serif and nothing else.
##
## The hold accumulates presentation time inside `tick(delta)` and feeds no
## gameplay decision (D-WALL). It has one source, the `&"key"` of the skip action
## or a touch index, so a second finger cannot restart or steal it and a release
## from another source cannot cancel it.
##
## Built from explicit sizes and no call to `get_viewport()`, because a bare
## `IntroSequence.new()` plays off the tree in some suites.

## The card asks to be skipped whole: the hold ran its full length.
signal skip_requested
## The card asks to move one card on early: Next was pressed or tapped.
signal next_requested

## The input action the key hold listens for; its key lives in `project.godot`.
const ACTION := &"skip_cutscene"
## Seconds the skip must be held. Distinct from `IntroSequence.HOLD_S`, the 3.2 s
## a card stays lit.
const SKIP_HOLD_S := 0.8
const KEY_LABEL := "Esc"
const HINT_TEXT := "Hold Esc to skip"
const NEXT_TEXT := "Next"
const SKIP_TEXT := "Skip"
const TOUCH_CAPTION := "Hold to skip"
const KEY_SOURCE := &"key"
const RING_POINTS := 48

var _touch_injected := false
var _touchscreen_available := false
var _launch_args := PackedStringArray()
var _next: Button = null
var _skip: Button = null
var _hint: Label = null
var _caption: Label = null
var _holding := false
var _source: Variant = null
var _held_s := 0.0
var _ring_center := Vector2.ZERO


## The fraction of the hold done after `held_s` seconds, 0 to 1. Static and pure,
## as `IntroSequence.stage_for` is, so the curve is assertable without a node.
static func progress_for(held_s: float) -> float:
	return clampf(held_s / SKIP_HOLD_S, 0.0, 1.0)


func _init() -> void:
	name = "CutsceneControls"
	mouse_filter = Control.MOUSE_FILTER_IGNORE


## A test replaces what the device reports, as `JoinScreen.use_touch_environment`
## does: a headless display has no touchscreen and a suite has no user args. The
## layout is fixed when `build` runs.
func use_touch_environment(touchscreen_available: bool, args: PackedStringArray) -> void:
	_touch_injected = true
	_touchscreen_available = touchscreen_available
	_launch_args = args


## Whether the touch layout (a Skip button) is the one built, decided by the rule
## the touch controls use.
func touch_layout() -> bool:
	if _touch_injected:
		return TouchControls.should_show(_touchscreen_available, _launch_args)
	return TouchControls.should_show(
		DisplayServer.is_touchscreen_available(), OS.get_cmdline_user_args()
	)


func build() -> void:
	_next = _make_button("Next", NEXT_TEXT)
	_next.pressed.connect(func() -> void: next_requested.emit())
	if touch_layout():
		_skip = _make_button("Skip", SKIP_TEXT)
		_caption = _make_label("Caption", TOUCH_CAPTION)
	else:
		_hint = _make_label("Hint", HINT_TEXT)


## Places every control from an explicit size. Geometry and type scale with the
## viewport the way the other fixed-size panels do (`UIScale`).
func relayout(viewport_size: Vector2) -> void:
	position = Vector2.ZERO
	size = viewport_size
	var factor := UIScale.factor_for_viewport(viewport_size)
	var margin := float(UITokens.SPACE_5) * factor
	var gap := float(UITokens.SPACE_3) * factor
	var button_size := Vector2(UITokens.BUTTON_MIN_WIDTH, UITokens.BUTTON_HEIGHT_TOUCH) * factor
	var font_px := roundi(float(UITokens.FONT_LABEL) * factor)
	var caption_px := roundi(float(UITokens.FONT_CAPTION) * factor)
	_next.add_theme_font_size_override("font_size", font_px)
	_next.size = button_size
	_next.position = viewport_size - Vector2(margin, margin) - button_size
	var ring_radius := UITokens.HOLD_RING_RADIUS * factor
	if _skip != null:
		_skip.add_theme_font_size_override("font_size", font_px)
		_skip.size = button_size
		_skip.position = Vector2(viewport_size.x - margin - button_size.x, margin)
		_caption.add_theme_font_size_override("font_size", caption_px)
		_caption.size = Vector2(button_size.x, _caption.get_minimum_size().y)
		_caption.position = _skip.position + Vector2(0.0, button_size.y + gap * 0.5)
		_ring_center = _skip.position + Vector2(-gap - ring_radius, button_size.y * 0.5)
	else:
		_hint.add_theme_font_size_override("font_size", caption_px)
		_hint.size = _hint.get_minimum_size()
		_hint.position = Vector2(
			(viewport_size.x - _hint.size.x) * 0.5, viewport_size.y - margin - _hint.size.y
		)
		_ring_center = _hint.position + Vector2(-gap - ring_radius, _hint.size.y * 0.5)
	queue_redraw()


func begin_hold(source: Variant) -> void:
	if _holding:
		return
	_holding = true
	_source = source
	_held_s = 0.0
	queue_redraw()


## Ends the hold only for the source that began it.
func end_hold(source: Variant) -> void:
	if _holding and typeof(source) == typeof(_source) and source == _source:
		cancel_hold()


func cancel_hold() -> void:
	_holding = false
	_source = null
	_held_s = 0.0
	queue_redraw()


func is_holding() -> bool:
	return _holding


func progress() -> float:
	return progress_for(_held_s)


## Accumulates presentation time while held (D-WALL: no gameplay decision reads
## it). True once the hold has run its full length.
func tick(delta: float) -> bool:
	if not _holding:
		return false
	_held_s += maxf(0.0, delta)
	queue_redraw()
	if _held_s >= SKIP_HOLD_S:
		skip_requested.emit()
		return true
	return false


## A screen touch over the card, routed here by `TouchControls` (which consumes
## every touch while a card is up). A press on Next asks for one card on, a press
## on Skip begins the hold, and a release ends the hold it began.
func handle_touch(touch: InputEventScreenTouch) -> void:
	if not touch.pressed:
		end_hold(touch.index)
	elif _next.get_global_rect().has_point(touch.position):
		next_requested.emit()
	elif _skip != null and _skip.get_global_rect().has_point(touch.position):
		begin_hold(touch.index)


func _draw() -> void:
	if _next == null:
		return
	var factor := UIScale.factor_for_viewport(size)
	var radius := UITokens.HOLD_RING_RADIUS * factor
	var width := UITokens.HOLD_RING_WIDTH * factor
	draw_arc(_ring_center, radius, 0.0, TAU, RING_POINTS, UITokens.BORDER, width, true)
	var fill := progress()
	if fill > 0.0:
		var from := -PI * 0.5
		draw_arc(
			_ring_center, radius, from, from + fill * TAU, RING_POINTS, UITokens.ACCENT, width, true
		)


func _make_button(node_name: String, text_value: String) -> Button:
	var button := Button.new()
	button.name = node_name
	button.text = text_value
	button.focus_mode = Control.FOCUS_NONE
	button.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(button)
	return button


func _make_label(node_name: String, text_value: String) -> Label:
	var label := Label.new()
	label.name = node_name
	label.text = text_value
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_color_override("font_color", UITokens.INK_MUTED)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(label)
	return label
