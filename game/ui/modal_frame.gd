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
const DEFAULT_PANEL_SIZE := UITokens.PANEL_MD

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
	return UITokens.BACKDROP


func _panel_color() -> Color:
	return UITokens.GROUND_PANEL


## Whether the panel scales with the viewport width through `UIScale`.
func _scales_with_viewport() -> bool:
	return true


## Whether the panel scale is also capped so the panel fits the viewport height,
## after the width scale. Opt-in; a panel that already fits is never shrunk.
## MODAL caps against the viewport height; DOCKED against the viewport height
## less both `dock_margin_px`, so a clamped panel's bottom lands at
## `size.y - dock_margin_px`.
func _clamps_to_viewport_height() -> bool:
	return false


## Called by `close()` after the frame is hidden. A subclass drops its own state
## here; it does not set `visible`.
func _reset_state() -> void:
	pass


## A title label: named "Title", at `UITokens.FONT_TITLE` in `UITokens.ACCENT`,
## centred vertically. The one place a title gets its size and accent. The
## caller sets its position and size and adds it to the panel.
func _title_label(text: String) -> Label:
	var label := Label.new()
	label.name = "Title"
	label.text = text
	label.add_theme_font_size_override("font_size", UITokens.FONT_TITLE)
	label.add_theme_color_override("font_color", UITokens.ACCENT)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label


## Sizes, scales and places the panel, capping the scale to the viewport height
## when `_clamps_to_viewport_height` is on. A subclass overrides this when its
## panel is placed by its own rule (level-up clamps only a grown panel).
func _layout_panel() -> void:
	if _panel == null:
		return
	var panel_size := _panel_size()
	var panel_scale := _panel_scale(panel_size)
	_panel.size = panel_size
	_panel.scale = Vector2.ONE * panel_scale
	if presentation == Presentation.DOCKED:
		_panel.position = Vector2(
			maxf(dock_margin_px, (size.x - panel_size.x * panel_scale) * 0.5),
			maxf(dock_margin_px, size.y - panel_size.y * panel_scale - dock_margin_px)
		)
	else:
		_panel.position = UIScale.centered_panel_position(size, panel_size, panel_scale)
	_fit_scroll()


## The width scale, capped to the room the panel has when the frame opts in to
## the height clamp. Reads `size`, which `_fit_to` sets before laying out.
func _panel_scale(panel_size: Vector2) -> float:
	if not _clamps_to_viewport_height():
		return _ui_scale
	var room := size
	if presentation == Presentation.DOCKED:
		room.y -= 2.0 * dock_margin_px
	return UIScale.fit_to_height(room, panel_size, _ui_scale)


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
