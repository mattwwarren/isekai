class_name ModalFrame
extends Control

## The shared frame of a local menu: a backdrop, a panel, the fit to the
## viewport, `is_open`/`close`, and a scroll region for content longer than the
## panel. Menu system spec, 2026-10-28.
##
## It holds no modal ordering and no hold logic. Each screen keeps its own rule
## for waiting out other modals, and the authority's hold on a body stays keyed
## on a menu the authority itself rendered (D-ORDER). It also knows nothing of a
## skill, a modifier or a verb: it lays out what a screen gives it.
##
## `MODAL` blocks the world behind a backdrop. `DOCKED` is a panel at the bottom
## edge with no backdrop whose root lets clicks through to the rest of the
## screen; the panel itself still takes them.

enum Presentation { MODAL, DOCKED }

## The gap a docked panel keeps from the screen edge.
const DOCK_MARGIN_PX := 20.0
## The inset of the scroll region inside the panel, on every side.
const SCROLL_INSET_PX := 12.0
const DEFAULT_BACKDROP := Color(0.02, 0.02, 0.04, 0.8)
const DEFAULT_PANEL_COLOR := Color(0.11, 0.12, 0.17, 0.98)
const DEFAULT_PANEL_SIZE := Vector2(700.0, 360.0)

## Set in the subclass's `_init`, before the node enters the tree.
var presentation := Presentation.MODAL
var dock_margin_px := DOCK_MARGIN_PX

var _backdrop: ColorRect = null
var _panel: ColorRect = null
var _content: VBoxContainer = null
var _ui_scale := 1.0


func _ready() -> void:
	visible = false
	mouse_filter = (
		Control.MOUSE_FILTER_STOP
		if presentation == Presentation.MODAL
		else Control.MOUSE_FILTER_IGNORE
	)
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)


func is_open() -> bool:
	return visible


## Hides the frame, then lets the subclass drop what it was showing.
func close() -> void:
	visible = false
	_reset_state()


## The vertical list inside a scrolling region that fills the panel, made once
## per frame. Null until `_rebuild_frame` has built a panel. Content that
## outgrows the panel scrolls vertically and never sideways.
func scroll_content() -> VBoxContainer:
	if _panel == null:
		return null
	if _content != null:
		return _content
	var scroll := ScrollContainer.new()
	scroll.name = "Scroll"
	scroll.position = Vector2.ONE * SCROLL_INSET_PX
	scroll.size = _panel_size() - Vector2.ONE * SCROLL_INSET_PX * 2.0
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_panel.add_child(scroll)
	_content = VBoxContainer.new()
	_content.name = "Content"
	_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(_content)
	return _content


## Hooks.


func _panel_size() -> Vector2:
	return DEFAULT_PANEL_SIZE


func _backdrop_color() -> Color:
	return DEFAULT_BACKDROP


func _panel_color() -> Color:
	return DEFAULT_PANEL_COLOR


## Whether the panel scales with the viewport width through `UIScale`.
func _scales_with_viewport() -> bool:
	return true


## Called by `close()` after the frame is hidden. A subclass drops its own state
## here; it does not set `visible`.
func _reset_state() -> void:
	pass


## Sizes, scales and places the panel. A subclass overrides this when its panel
## is placed by its own rule (level-up clamps to the viewport height).
func _layout_panel() -> void:
	if _panel == null:
		return
	var panel_size := _panel_size()
	_panel.size = panel_size
	_panel.scale = Vector2.ONE * _ui_scale
	if presentation == Presentation.DOCKED:
		_panel.position = Vector2(
			maxf(dock_margin_px, (size.x - panel_size.x * _ui_scale) * 0.5),
			maxf(dock_margin_px, size.y - panel_size.y * _ui_scale - dock_margin_px)
		)
	else:
		_panel.position = UIScale.centered_panel_position(size, panel_size, _ui_scale)
	_fit_scroll()


## Frees every child, then builds the backdrop (modal only) and the panel, and
## returns the panel for the subclass to fill.
func _rebuild_frame() -> ColorRect:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_backdrop = null
	_content = null
	if presentation == Presentation.MODAL:
		_backdrop = ColorRect.new()
		_backdrop.name = "Backdrop"
		_backdrop.color = _backdrop_color()
		_backdrop.size = size
		_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
		add_child(_backdrop)
	_panel = ColorRect.new()
	_panel.name = "Panel"
	_panel.color = _panel_color()
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_panel)
	_layout_panel()
	return _panel


func _fit_viewport() -> void:
	_fit_to(get_viewport_rect().size)


## The fit, with the viewport size as an argument so a test can pin it: a
## headless viewport is 64x64.
func _fit_to(viewport_size: Vector2) -> void:
	position = Vector2.ZERO
	size = viewport_size
	_ui_scale = UIScale.factor_for_viewport(viewport_size) if _scales_with_viewport() else 1.0
	if _backdrop != null:
		_backdrop.size = viewport_size
	_layout_panel()


func _fit_scroll() -> void:
	if _content == null:
		return
	var scroll := _content.get_parent() as ScrollContainer
	if scroll != null:
		scroll.size = _panel_size() - Vector2.ONE * SCROLL_INSET_PX * 2.0
