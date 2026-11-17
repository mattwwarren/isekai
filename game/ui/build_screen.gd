class_name BuildScreen
extends Control

## A deliberately plain build readout. The game is about discovering a build
## through play, so this exposes the choices and the model-invented skills
## without pretending there is a traditional skill tree to click through.
##
## One scroll area holds the header, summary and slot lines (the `_content`
## label) and then one row per held skill (#782): its sigil, name, mana cost,
## displayed proficiency and its mana-free effects line, from `SkillReadout.rows_for`
## (RFC 0018 B2). It scrolls, so a body holding dozens of skills can still read every one.
##
## Beside the scroll area sits the attributes section (RFC 0017 B2, #1067), a fixed
## column OUTSIDE the scroll because a finger cannot scroll this screen: the touch
## layer consumes drags while it is up. Under both are the status line, the hint and
## Close. The panel is `panel_size_for(viewport)`: 780 wide, and as tall as the
## viewport allows between 374 and 470, so a body's controls keep their full finger
## size at 844x390 and any smaller or unpinned viewport gets that same layout.
## Where the viewport has room the panel shifts right of the pool panel (#1165) so its
## numbers stay readable. Where 780 does not fit beside the pool panel but a narrower panel
## does (844x390, #1166) it narrows to the room between the pool panel and the right edge
## (`panel_width_for`), and each skill row wraps its name under that width. A pinned tiny or
## headless viewport has no such room and stays 780 wide and centred, as it always was.

const PANEL_MIN_HEIGHT := 374.0
const VIEWPORT_MARGIN := 16.0
const SCROLL_AT := Vector2(28.0, 16.0)
## The section's left edge is this far from the panel's right edge.
const SECTION_INSET := 328.0
## The scroll area gives up this much width and height to the section and the bottom bar.
const SCROLL_TRIM := Vector2(372.0, 74.0)
const BAR_HEIGHT := 18.0
const BAR_TEXT_TRIM := 180.0
const CLOSE_SIZE := Vector2(112.0, 34.0)
## The narrowest the scroll area may get when the panel narrows beside the pool panel: with
## `SCROLL_TRIM.x` that is 532, so a tight viewport keeps the full-width panel instead.
const NARROW_SCROLL_MIN := 160.0

var arena: Arena = null
var player: PlayerActor = null
var _content: Label = null
var _panel: ColorRect = null
var _scroll: ScrollContainer = null
var _rows: VBoxContainer = null
var _attributes: AttributeSection = null
var _status: Label = null
var _hint: Label = null
var _close: Button = null
## True while the panel is narrower than `UITokens.PANEL_LG`, which is how the rows are laid out.
var _narrow := false


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)
	_build()


func toggle() -> void:
	visible = not visible
	if visible:
		# The pool panel's edge may have moved since the last layout (a touch safe inset).
		_layout()
		refresh()
		_focus_scroll()


func refresh() -> void:
	if _content == null or arena == null or player == null:
		return
	var floor := FloorState.with_name(
		"Floor %d" % arena.floor_index, arena.floor_state.floor_name()
	)
	var lines := [
		"BUILD",
		"",
		(
			(
				"%s   •   Level %d   •   %d/%d XP   •   %d upgrade point(s)   •   %d ember(s)"
				% [
					floor,
					arena.run_state.level,
					arena.run_state.experience,
					arena.run_level_up.xp_to_next_level(),
					arena.run_state.upgrade_points,
					arena.run_state.embers,
				]
			)
			+ AttributeReadout.header_suffix(
				AttributePoints.unspent_for(arena.run_state.attribute_points, player.actor_id)
			)
		),
		"",
	]
	for line in arena.run_state.build_summary(player):
		lines.append("• " + line)
	# The body's own slots only (D-BODY, RFC 0011); none before any
	# `slots` object has arrived.
	var slot_lines := RunSlots.build_lines(arena.run_state.body_slots, player.actor_id)
	if not slot_lines.is_empty():
		lines.append("")
		lines.append_array(slot_lines)
	_content.text = "\n".join(lines)
	_rebuild_rows()
	_attributes.setup(arena, player, _status)
	_attributes.sync()


## The skill rows, in ledger order.
func skill_rows() -> Array[Control]:
	var rows: Array[Control] = []
	if _rows == null:
		return rows
	for child: Node in _rows.get_children():
		rows.append(child as Control)
	return rows


func skill_scroll() -> ScrollContainer:
	return _scroll


## The attributes column beside the scroll area (RFC 0017 B2).
func attribute_section() -> AttributeSection:
	return _attributes


## The stage the host reached for this body's last Place, for the section to show.
func resolve_placement(stage: String, reason: String) -> void:
	if _attributes != null:
		_attributes.resolve(stage, reason)


## The panel for a viewport: 780 wide always, and tall as the viewport allows between
## 374 and 470. Clamped by size rather than scaled, so a 44 px Place button never
## shrinks below finger size, and floored, so any viewport at or below 796x390 (the
## headless default included) gets the 844x390 layout.
static func panel_size_for(viewport: Vector2) -> Vector2:
	var largest := UITokens.PANEL_LG
	return Vector2(largest.x, clampf(viewport.y - VIEWPORT_MARGIN, PANEL_MIN_HEIGHT, largest.y))


## The panel's left edge: centred, unless that puts it over the pool panel and it fits
## right of `clear_x` (the pool panel's right edge plus a margin) inside the viewport, then
## `clear_x`. Where it cannot fit right of the pool panel (844x390, a pinned or headless
## viewport) it stays centred, exactly as before (#1165).
static func panel_left_for(viewport: Vector2, panel_width: float, clear_x: float) -> float:
	var centred := (viewport.x - panel_width) * 0.5
	if centred >= clear_x:
		return centred
	if clear_x + panel_width <= viewport.x:
		return clear_x
	return centred


## The panel's width at `viewport_x` with the pool panel's right edge plus margin at `clear_x`:
## 780 wherever it fits beside the pool panel (or there is no pool panel, `clear_x` 0), or where
## the room left of the right edge would leave the scroll area under `NARROW_SCROLL_MIN`; else
## that room, margin to margin.
static func panel_width_for(viewport_x: float, clear_x: float) -> float:
	var full := UITokens.PANEL_LG.x
	if clear_x <= 0.0 or clear_x + full <= viewport_x:
		return full
	var room := viewport_x - clear_x - VIEWPORT_MARGIN
	if room < SCROLL_TRIM.x + NARROW_SCROLL_MIN:
		return full
	return room


## Where the pool panel's right edge plus its margin is, or 0.0 with no player or no pool
## panel (a bare screen stays centred).
func _pool_clear_x() -> float:
	if player == null:
		return 0.0
	var pool := player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel
	if pool == null:
		return 0.0
	return pool.right_edge(size) + UITokens.SPACE_4


## Old rows are freed now rather than queued: a run-state sync refreshes this
## screen while it is hidden, and a queued row would sit outside the tree until
## the next idle frame. Safe because nothing inside a row calls back into here.
func _rebuild_rows() -> void:
	for child: Node in _rows.get_children():
		child.free()
	var rows := SkillReadout.rows_for(player.actor_id)
	for index: int in rows.size():
		_rows.add_child(_row(index, rows[index], _narrow))


## One skill row. Wide, its head is sigil, name, cost, proficiency in one line. Narrow (beside the
## pool panel at 844x390, #1166) a long name would set the row's minimum width past the scroll area,
## so the name wraps and the cost drops to a line of its own under the head, hidden when empty.
func _row(index: int, row: Dictionary, narrow := false) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.name = "Row_%d" % index
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var head := HBoxContainer.new()
	head.name = "Head"
	box.add_child(head)
	# The sigil, name, cost, proficiency order is `SkillReadout.LISTING_ORDER`'s, shared with the
	# level-up card. The effect line below is mana-free; the cost has its own label.
	var sigil := SigilView.new()
	sigil.name = "Sigil"
	sigil.set_sigil(row["sigil"])
	head.add_child(sigil)
	var title := _label("Name", str(row["name"]), UITokens.FONT_LABEL)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title)
	var cost := _label("Cost", str(row["cost"]), UITokens.FONT_LABEL)
	if narrow:
		title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		cost.visible = not cost.text.is_empty()
	else:
		head.add_child(cost)
	head.add_child(_label("Proficiency", str(row["percent_text"]), UITokens.FONT_LABEL))
	if narrow:
		box.add_child(cost)
	var effect_line := str(row["effects_line"])
	var effects := _label(
		"Effects",
		SkillReadout.NO_EFFECTS if effect_line.is_empty() else effect_line,
		UITokens.FONT_CAPTION
	)
	effects.add_theme_color_override("font_color", UITokens.INK_MUTED)
	effects.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	effects.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(effects)
	return box


func _label(node_name: String, text: String, font_size: int) -> Label:
	var label := Label.new()
	label.name = node_name
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	return label


func _bar_label(node_name: String, text: String) -> Label:
	var label := _label(node_name, text, UITokens.FONT_CAPTION)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.clip_text = true
	return label


## Keyboard scrolling needs focus; wheel and drag work without it.
func _focus_scroll() -> void:
	if _scroll != null and _scroll.is_inside_tree():
		_scroll.grab_focus()


func _unhandled_input(input: InputEvent) -> void:
	if not input.is_action_pressed("build_menu"):
		return
	toggle()
	get_viewport().set_input_as_handled()


func _process(_delta: float) -> void:
	# A pushed `attributes`, a fight starting or a link change repaints the section
	# without a `refresh()`.
	if visible and _attributes != null:
		_attributes.sync()


func _fit_viewport() -> void:
	_fit_to(get_viewport_rect().size)


## The fit, with the viewport size as an argument so a test can pin it.
func _fit_to(viewport_size: Vector2) -> void:
	position = Vector2.ZERO
	size = viewport_size
	_layout()


## Places the panel and everything on it from the panel size. The panel stays centred,
## except where it fits right of the pool panel and centring would cover it (`panel_left_for`);
## where it fits neither it sits partly off screen below 796x390, as the old one did.
func _layout() -> void:
	# Before `_build` on the first call, from `_ready`.
	if _panel == null:
		return
	var panel_size := panel_size_for(size)
	panel_size.x = panel_width_for(size.x, _pool_clear_x())
	_panel.size = panel_size
	_panel.position = Vector2(
		panel_left_for(size, panel_size.x, _pool_clear_x()), (size.y - panel_size.y) * 0.5
	)
	_scroll.position = SCROLL_AT
	_scroll.size = panel_size - SCROLL_TRIM
	_attributes.position = Vector2(panel_size.x - SECTION_INSET, SCROLL_AT.y)
	var bar_width := panel_size.x - BAR_TEXT_TRIM
	_status.position = Vector2(SCROLL_AT.x, panel_size.y - 50.0)
	_status.size = Vector2(bar_width, BAR_HEIGHT)
	_hint.position = Vector2(SCROLL_AT.x, panel_size.y - 30.0)
	_hint.size = Vector2(bar_width, BAR_HEIGHT)
	_close.position = Vector2(panel_size.x - 140.0, panel_size.y - 48.0)
	_close.size = CLOSE_SIZE
	var narrow := panel_size.x < UITokens.PANEL_LG.x
	if narrow != _narrow:
		_narrow = narrow
		if player != null and _rows != null:
			_rebuild_rows()


func _build() -> void:
	var panel := ColorRect.new()
	panel.name = "Panel"
	panel.color = UITokens.GROUND_PANEL
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(panel)
	_panel = panel
	# In `ConversationScreen`'s transcript shape: vertical only, one VBox inside.
	_scroll = ScrollContainer.new()
	_scroll.name = "SkillScroll"
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.focus_mode = Control.FOCUS_ALL
	panel.add_child(_scroll)
	var body := VBoxContainer.new()
	body.name = "SkillBody"
	body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 10)
	_scroll.add_child(body)
	_content = Label.new()
	_content.name = "Content"
	_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_content.add_theme_font_size_override("font_size", UITokens.FONT_LABEL)
	_content.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_child(_content)
	_rows = VBoxContainer.new()
	_rows.name = "SkillRows"
	_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows.add_theme_constant_override("separation", 8)
	body.add_child(_rows)
	_attributes = AttributeSection.new()
	panel.add_child(_attributes)
	_status = _bar_label("Status", "")
	panel.add_child(_status)
	_hint = _bar_label("Hint", "B or Close to return")
	panel.add_child(_hint)
	_close = Button.new()
	_close.name = "CloseButton"
	_close.text = "Close"
	_close.pressed.connect(toggle)
	panel.add_child(_close)
	_layout()


func open() -> void:
	if get_child_count() == 0:
		_build()
	visible = true
	_layout()
	refresh()
	_focus_scroll()
