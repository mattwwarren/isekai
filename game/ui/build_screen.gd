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

const PANEL_SIZE := Vector2(560.0, 430.0)

var arena: Arena = null
var player: PlayerActor = null
var _content: Label = null
var _panel: ColorRect = null
var _scroll: ScrollContainer = null
var _rows: VBoxContainer = null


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
			"%s   •   Level %d   •   %d/%d XP   •   %d upgrade point(s)   •   %d ember(s)"
			% [
				floor,
				arena.run_state.level,
				arena.run_state.experience,
				arena.run_level_up.xp_to_next_level(),
				arena.run_state.upgrade_points,
				arena.run_state.embers,
			]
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


## Old rows are freed now rather than queued: a run-state sync refreshes this
## screen while it is hidden, and a queued row would sit outside the tree until
## the next idle frame. Safe because nothing inside a row calls back into here.
func _rebuild_rows() -> void:
	for child: Node in _rows.get_children():
		child.free()
	var rows := SkillReadout.rows_for(player.actor_id)
	for index: int in rows.size():
		_rows.add_child(_row(index, rows[index]))


func _row(index: int, row: Dictionary) -> VBoxContainer:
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
	head.add_child(_label("Cost", str(row["cost"]), UITokens.FONT_LABEL))
	head.add_child(_label("Proficiency", str(row["percent_text"]), UITokens.FONT_LABEL))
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


## Keyboard scrolling needs focus; wheel and drag work without it.
func _focus_scroll() -> void:
	if _scroll != null and _scroll.is_inside_tree():
		_scroll.grab_focus()


func _unhandled_input(input: InputEvent) -> void:
	if not input.is_action_pressed("build_menu"):
		return
	toggle()
	get_viewport().set_input_as_handled()


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	# Before `_build` on the first call, from `_ready`.
	if _panel != null:
		_panel.position = (size - PANEL_SIZE) * 0.5


func _build() -> void:
	var panel := ColorRect.new()
	panel.name = "Panel"
	panel.color = UITokens.GROUND_PANEL
	panel.size = PANEL_SIZE
	panel.position = (size - PANEL_SIZE) * 0.5
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(panel)
	_panel = panel
	# In `ConversationScreen`'s transcript shape: vertical only, one VBox inside.
	_scroll = ScrollContainer.new()
	_scroll.name = "SkillScroll"
	_scroll.position = Vector2(28.0, 24.0)
	_scroll.size = PANEL_SIZE - Vector2(56.0, 100.0)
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
	var hint := Label.new()
	hint.text = "B or Close to return"
	hint.position = Vector2(28.0, PANEL_SIZE.y - 40.0)
	hint.size = Vector2(PANEL_SIZE.x - 210.0, 24.0)
	hint.add_theme_font_size_override("font_size", UITokens.FONT_CAPTION)
	panel.add_child(hint)
	var close := Button.new()
	close.name = "CloseButton"
	close.text = "Close"
	close.position = Vector2(PANEL_SIZE.x - 140.0, PANEL_SIZE.y - 52.0)
	close.size = Vector2(112.0, 34.0)
	close.pressed.connect(toggle)
	panel.add_child(close)


func open() -> void:
	if get_child_count() == 0:
		_build()
	visible = true
	refresh()
	_focus_scroll()
