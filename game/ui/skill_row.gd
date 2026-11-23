class_name SkillRow
extends Control

## The skill row (RFC 0018 H3, #1087): the local body's fireable skills, one line each (sigil,
## name, cost chip) under a header with the Armed entry. It lights a skill's sigil and line for
## `LIT_MS` on the frame its fire lands, and dims one the body cannot carry.
##
## Built inside `PoolPanel` as its last stack child, so it exists only on the local body's panel
## (D-SELF). It reads the replicated `skill_fire_seq` and `recent_skill_fires` (D-AUTH): it never
## simulates a fire, and it writes nothing on the body.
##
## Hit testing is by fixed geometry (header, then `SKILL_ROW_MAX_SHOWN` lines, then the reason
## caption), so desktop, hover and touch share `activate_local`. A dim line shows its reason; the
## Armed zone opens Armed; any other point on the row toggles Build. Every child is
## `MOUSE_FILTER_IGNORE`; only this Control takes the mouse.

const NODE_NAME := "SkillRow"
## How long a fired skill stays lit. Equal to `FeedbackParams.skill_fire_text_fade_ms`, so the
## floating line and the sigil end together; a test pins the two equal.
const LIT_MS := 700
## How long a tapped dim line keeps its reason on screen.
const REASON_MS := 1600
const MAX_SHOWN := UITokens.SKILL_ROW_MAX_SHOWN
const ENTRIES := ["build", "armed"]

var player: PlayerActor = null
## The phone top-row form (#1192): one line of chips, the Armed entry at the right end.
var _compact := false

var _shown_key := ""
var _baselined := false
var _last_seq := 0
var _cells: Array[Dictionary] = []
## skill id -> wall-clock ms the lit state ends.
var _lit_until_ms: Dictionary = {}
var _hover_index := -1
var _tap_index := -1
var _reason_until_ms := 0
## The clock the last `tick` ran on, so a refresh between ticks paints against the same time.
var _now_ms := 0
var _caption: Label = null
var _armed_label: Label = null
var _stack: BoxContainer = null
var _header: HBoxContainer = null
var _cells_box: BoxContainer = null
var _reason_label: Label = null


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	custom_minimum_size = Vector2(UITokens.SKILL_ROW_WIDTH, design_height())
	size = custom_minimum_size
	mouse_exited.connect(_on_pointer_left)


func _ready() -> void:
	_build()


func _process(_delta: float) -> void:
	tick(_now())


## The row's height at its fixed design size. The panel fits against this, not the live count, so
## its scale never changes as skills come and go.
static func design_height() -> float:
	return (
		UITokens.SKILL_ROW_HEADER_HEIGHT
		+ UITokens.SKILL_ROW_LINE_HEIGHT * UITokens.SKILL_ROW_MAX_SHOWN
		+ UITokens.SKILL_ROW_REASON_HEIGHT
	)


## True for the row itself. The strike guard and the touch helper use it to tell the row from
## every other control.
static func is_hud_control(control: Control) -> bool:
	return control is SkillRow


## True when a mouse-button event bound to `action` is held while the pointer is over the row.
## A keyboard-bound press never counts, so a key strike still goes through while the mouse rests
## on the row. `hovered` is the control the viewport reports under the pointer.
static func swallows_press(action: StringName, hovered: Control) -> bool:
	if not is_hud_control(hovered):
		return false
	for event: InputEvent in InputMap.action_get_events(action):
		if event is InputEventMouseButton:
			if Input.is_mouse_button_pressed((event as InputEventMouseButton).button_index):
				return true
	return false


## Reads the body and writes the list, the caption and the cell states. Called every frame from
## `PoolPanel.refresh`, so it stays cheap: the cells are rebuilt only when the id list changes.
func refresh() -> void:
	if _caption == null:
		return
	var skills := SkillRowReadout.entries(player)
	var ids: Array[String] = []
	for skill: Dictionary in skills:
		ids.append(str(skill["id"]))
	var key := ",".join(ids)
	if key != _shown_key:
		_rebuild(skills, key)
	_caption.text = SkillRowReadout.header_text(skills.size())
	var mana := player.mana_component.current if player != null else 0.0
	for index: int in range(_cells.size()):
		var cell: Dictionary = _cells[index]
		var skill: Dictionary = skills[index]
		var cost := SkillRowReadout.cost_of(skill)
		cell["dim"] = cost > 0.0 and not SkillRowReadout.affordable(cost, mana)
		cell["free"] = cost <= 0.0
		cell["cost_text"] = SkillRowReadout.cost_text(skill)
		cell["reason"] = SkillRowReadout.reason(skill, mana) if cell["dim"] else ""
	_paint_cells()
	_layout_compact()


## Advances the row to `now_ms`: diffs the fire counter, expires the lit and reason deadlines and
## writes the states. Tests call it with an injected clock; the live row passes the wall clock.
func tick(now_ms: int) -> void:
	if player == null or _caption == null:
		return
	_now_ms = now_ms
	var seq := player.skill_fire_seq
	if not _baselined:
		_baselined = true
		_last_seq = seq
	elif seq != _last_seq:
		var fresh := seq - _last_seq
		_last_seq = seq
		for id: Variant in SkillRowReadout.fresh_ids(player.recent_skill_fires, fresh):
			_lit_until_ms[str(id)] = now_ms + LIT_MS
	for id: Variant in _lit_until_ms.keys():
		if now_ms >= int(_lit_until_ms[id]):
			_lit_until_ms.erase(id)
	_write_reason(now_ms)
	_paint_cells()


## One hit test for every input path. Returns true when the point is on the row.
func activate_local(local_point: Vector2, now_ms: int) -> bool:
	if not Rect2(Vector2.ZERO, _rect_size()).has_point(local_point):
		return false
	if _armed_zone().has_point(local_point):
		TouchArmedEntry.toggle(player)
		return true
	var index := _cell_index_at(local_point)
	if index >= 0 and bool(_cells[index]["dim"]):
		_tap_index = index
		_reason_until_ms = now_ms + REASON_MS
		_write_reason(now_ms)
		return true
	if player != null:
		var build := player.screens.build_screen()
		if build != null:
			build.toggle()
	return true


## The touch path: a global point (the touch position) mapped into the row. False off the row, so
## the caller can fall through to the aim pointer.
func activate_at(global_point: Vector2, now_ms: int) -> bool:
	var local: Vector2 = get_global_transform().affine_inverse() * global_point
	if not Rect2(Vector2.ZERO, _rect_size()).has_point(local):
		return false
	return activate_local(local, now_ms)


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index == MOUSE_BUTTON_LEFT and button.pressed:
			activate_local(button.position, _now())
			accept_event()
	elif event is InputEventMouseMotion:
		_hover_index = _cell_index_at((event as InputEventMouseMotion).position)
		if _hover_index >= 0 and not bool(_cells[_hover_index]["dim"]):
			_hover_index = -1
		_write_reason(_now())


func _on_pointer_left() -> void:
	_hover_index = -1
	_write_reason(_now())


func cell_count() -> int:
	return _cells.size()


func cell_ids() -> Array[String]:
	var ids: Array[String] = []
	for cell: Dictionary in _cells:
		ids.append(str(cell["id"]))
	return ids


func is_lit(id: String) -> bool:
	return _lit_until_ms.has(id)


func is_dim(id: String) -> bool:
	for cell: Dictionary in _cells:
		if str(cell["id"]) == id:
			return bool(cell["dim"])
	return false


func reason_text() -> String:
	return _reason_label.text if _reason_label != null else ""


func reason_visible() -> bool:
	return _reason_label != null and _reason_label.visible


func header_text() -> String:
	return _caption.text if _caption != null else ""


func _now() -> int:
	return Time.get_ticks_msec()  # wall-clock: presentation


## Set in the compact form (#1192): the row is the width its panel gave it and one line high.
## The default is the full-size design, so the column form is unchanged.
func set_compact(on: bool) -> void:
	if on == _compact:
		return
	_compact = on
	_stack.vertical = not on
	_cells_box.vertical = not on
	_stack.custom_minimum_size = Vector2.ZERO if on else _rect_size()
	_cells_box.custom_minimum_size = (
		Vector2.ZERO
		if on
		else Vector2(0.0, UITokens.SKILL_ROW_LINE_HEIGHT * UITokens.SKILL_ROW_MAX_SHOWN)
	)
	custom_minimum_size = (
		Vector2(0.0, UITokens.SKILL_ROW_LINE_HEIGHT)
		if on
		else Vector2(UITokens.SKILL_ROW_WIDTH, design_height())
	)
	size = custom_minimum_size
	_caption.visible = not on
	_reason_label.autowrap_mode = TextServer.AUTOWRAP_OFF if on else TextServer.AUTOWRAP_WORD_SMART
	_reason_label.clip_text = on
	_reason_label.custom_minimum_size.y = (
		UITokens.SKILL_ROW_LINE_HEIGHT if on else UITokens.SKILL_ROW_REASON_HEIGHT
	)
	# The header takes the room the chips leave and ends at the row's right edge.
	_header.alignment = BoxContainer.ALIGNMENT_END if on else BoxContainer.ALIGNMENT_BEGIN
	_header.size_flags_horizontal = Control.SIZE_EXPAND_FILL if on else Control.SIZE_FILL
	if not on:
		_stack.size = _rect_size()
	_reorder_for_form()
	for cell: Dictionary in _cells:
		(cell["name"] as Label).visible = not on
	_layout_compact()


func _reorder_for_form() -> void:
	if _compact:
		# Chips left, the reason in their place, the Armed entry at the right end.
		_stack.move_child(_cells_box, 0)
		_stack.move_child(_reason_label, 1)
		_stack.move_child(_header, 2)
	else:
		_stack.move_child(_header, 0)
		_stack.move_child(_cells_box, 1)
		_stack.move_child(_reason_label, 2)


## The overflow caption shows in the compact form only when skills are held back.
func _header_is_overflow() -> bool:
	return _caption != null and _caption.text != SkillRowReadout.HEADER


## The width the Armed entry draws at in the compact form: its own minimum, never the design token
## alone, so a wider label still gets its room.
func _armed_width() -> float:
	return maxf(UITokens.SKILL_ROW_ARMED_WIDTH, _armed_label.get_combined_minimum_size().x)


## The width a chip line draws at in the compact form (sigil, gap and cost chip). It is measured
## from the line, not taken from `SKILL_ROW_CHIP_WIDTH`: the token is a design number and the line
## draws wider (#1196), so counting slots from it placed chips and the Armed entry past the row.
func _chip_width(index: int) -> float:
	return (_cells[index]["line"] as Control).get_combined_minimum_size().x


## The width of the first `slots` chips laid end to end.
func _chips_width(slots: int) -> float:
	var total := 0.0
	for index: int in range(slots):
		total += _chip_width(index)
	return total


## How many chips fit beside the Armed entry in the compact form: as many whole chips as the row
## holds after the Armed entry's width. It is fewer than the cells when the row is short; every
## skill stays reachable through the overflow caption and the open list (D-INPUT).
func _compact_slots() -> int:
	var room := _rect_size().x - _armed_width()
	var slots := 0
	var used := 0.0
	for index: int in range(_cells.size()):
		used += _chip_width(index)
		if used > room:
			break
		slots += 1
	return slots


## Shows the chips that fit, and the reason in place of the chips while it is up. The Armed entry
## sits at the row's right end, where `_armed_zone` takes the tap.
func _layout_compact() -> void:
	if _cells_box == null:
		return
	var slots := _compact_slots()
	for index: int in range(_cells.size()):
		(_cells[index]["line"] as Control).visible = not _compact or index < slots
	_cells_box.visible = not (_compact and _reason_label.visible)
	_caption.visible = not _compact or (_header_is_overflow() and _caption_fits(slots))
	if _compact:
		var width := _rect_size().x
		if not is_equal_approx(_stack.size.x, width):
			_stack.size = Vector2(width, _stack.size.y)


## True when the compact form has room, beside the Armed entry and the `slots` chips, for the
## overflow caption and the header's separation (#1196). A caption that would run past the row
## edge is hidden rather than cut.
func _caption_fits(slots: int) -> bool:
	var separation := float(_header.get_theme_constant("separation"))
	var room := _rect_size().x - _armed_width() - separation - _chips_width(slots)
	return room >= _caption.get_minimum_size().x


func _rect_size() -> Vector2:
	if _compact:
		return size
	return Vector2(UITokens.SKILL_ROW_WIDTH, design_height())


func _armed_zone() -> Rect2:
	var width := _rect_size().x
	return Rect2(
		Vector2(width - UITokens.SKILL_ROW_ARMED_WIDTH, 0.0),
		Vector2(
			UITokens.SKILL_ROW_ARMED_WIDTH,
			_rect_size().y if _compact else UITokens.SKILL_ROW_HEADER_HEIGHT
		)
	)


## The line under `local_point`, or -1 for the header, the reason caption or an empty slot.
func _cell_index_at(local_point: Vector2) -> int:
	if _compact:
		if local_point.x < 0.0 or local_point.y < 0.0 or local_point.y > _rect_size().y:
			return -1
		var edge := 0.0
		for index: int in range(_compact_slots()):
			edge += _chip_width(index)
			if local_point.x < edge:
				return index
		return -1
	var top := UITokens.SKILL_ROW_HEADER_HEIGHT
	if local_point.y < top or local_point.x < 0.0 or local_point.x > UITokens.SKILL_ROW_WIDTH:
		return -1
	var index := int((local_point.y - top) / UITokens.SKILL_ROW_LINE_HEIGHT)
	return index if index < _cells.size() else -1


func _write_reason(now_ms: int) -> void:
	if _reason_label == null:
		return
	var index := -1
	if _hover_index >= 0:
		index = _hover_index
	elif _tap_index >= 0 and now_ms < _reason_until_ms:
		index = _tap_index
	var wanted := index >= 0 and index < _cells.size() and bool(_cells[index]["dim"])
	if wanted:
		var text := str(_cells[index]["reason"])
		if _reason_label.text != text:
			_reason_label.text = text
	if _reason_label.visible != wanted:
		_reason_label.visible = wanted
	if not wanted and _reason_label.text != "":
		_reason_label.text = ""
	_layout_compact()


func _rebuild(skills: Array, key: String) -> void:
	for child: Node in _cells_box.get_children():
		_cells_box.remove_child(child)
		child.queue_free()
	_cells.clear()
	for index: int in range(mini(skills.size(), MAX_SHOWN)):
		var skill: Dictionary = skills[index]
		var line := _build_line()
		var cell := {
			"id": str(skill["id"]),
			"line": line,
			"sigil": line.get_node("Row/Sigil") as SigilView,
			"name": line.get_node("Row/Name") as Label,
			"chip": line.get_node("Row/Chip") as PanelContainer,
			"dim": false,
			"free": false,
			"lit": false,
			"cost_text": "",
			"reason": "",
			"state": "",
		}
		(cell["sigil"] as SigilView).set_sigil(SkillSigil.compose(skill), VerbMark.SMALLEST_PX)
		(cell["name"] as Label).text = str(skill.get("name", ""))
		(cell["name"] as Label).visible = not _compact
		_cells.append(cell)
		_cells_box.add_child(line)
	_shown_key = key
	_layout_compact()


func _build_line() -> PanelContainer:
	var line := PanelContainer.new()
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.custom_minimum_size.y = UITokens.SKILL_ROW_LINE_HEIGHT
	line.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	var row := HBoxContainer.new()
	row.name = "Row"
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", UITokens.SPACE_1)
	line.add_child(row)
	var sigil := SigilView.new()
	sigil.name = "Sigil"
	row.add_child(sigil)
	var name_label := Label.new()
	name_label.name = "Name"
	name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	name_label.clip_text = true
	name_label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_label.add_theme_font_size_override("font_size", UITokens.FONT_BODY)
	row.add_child(name_label)
	var chip := VerbCostChip.make_chip(
		SkillRowReadout.COST_CHIP, PoolReadout.hue(&"mana"), PoolReadout.hue(&"mana")
	)
	chip.name = "Chip"
	chip.visible = true
	row.add_child(chip)
	return line


func _build() -> void:
	_stack = BoxContainer.new()
	_stack.name = "Stack"
	_stack.vertical = true
	_stack.add_theme_constant_override("separation", 0)
	_stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stack.custom_minimum_size = _rect_size()
	add_child(_stack)

	_header = HBoxContainer.new()
	_header.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_header.custom_minimum_size.y = UITokens.SKILL_ROW_HEADER_HEIGHT
	_stack.add_child(_header)
	_caption = _caption_label(UITokens.INK_MUTED)
	_caption.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_header.add_child(_caption)
	_armed_label = _caption_label(UITokens.INK)
	_armed_label.text = TouchArmedEntry.LABEL
	_armed_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_armed_label.custom_minimum_size.x = UITokens.SKILL_ROW_ARMED_WIDTH
	_header.add_child(_armed_label)

	_cells_box = BoxContainer.new()
	_cells_box.name = "Cells"
	_cells_box.vertical = true
	_cells_box.add_theme_constant_override("separation", 0)
	_cells_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_cells_box.custom_minimum_size.y = (
		UITokens.SKILL_ROW_LINE_HEIGHT * UITokens.SKILL_ROW_MAX_SHOWN
	)
	_stack.add_child(_cells_box)

	_reason_label = _caption_label(UITokens.INK_MUTED)
	_reason_label.name = "Reason"
	_reason_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_reason_label.custom_minimum_size.y = UITokens.SKILL_ROW_REASON_HEIGHT
	_reason_label.visible = false
	_stack.add_child(_reason_label)


func _caption_label(color: Color) -> Label:
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", UITokens.FONT_CAPTION)
	label.add_theme_color_override("font_color", color)
	return label


## Writes each cell's ink, ground and chip only where its state moved, so the theme is not
## re-notified every frame. Lit and dim are independent: a line can be lit and dim at once.
func _paint_cells() -> void:
	for cell: Dictionary in _cells:
		var id := str(cell["id"])
		var lit := _lit_until_ms.has(id) and _now_ms < int(_lit_until_ms[id])
		var dim := bool(cell["dim"])
		var free := bool(cell["free"])
		var state := "%s|%s|%s|%s" % [lit, dim, free, cell["cost_text"]]
		if state == str(cell["state"]):
			continue
		cell["state"] = state
		cell["lit"] = lit
		_apply(cell, lit, dim, free)


func _apply(cell: Dictionary, lit: bool, dim: bool, free: bool) -> void:
	var sigil := cell["sigil"] as SigilView
	var mark_ink := UITokens.INK_DISABLED if dim else UITokens.INK
	var frame_ink := UITokens.INK if lit else (UITokens.INK_DISABLED if dim else UITokens.INK_MUTED)
	sigil.ink = mark_ink
	sigil.frame_ink = frame_ink
	sigil.queue_redraw()
	var line := cell["line"] as PanelContainer
	if lit:
		var ground := StyleBoxFlat.new()
		ground.bg_color = UITokens.GROUND_HOVER
		line.add_theme_stylebox_override("panel", ground)
	else:
		line.add_theme_stylebox_override("panel", StyleBoxEmpty.new())
	(cell["name"] as Label).add_theme_color_override(
		"font_color", UITokens.INK_DISABLED if dim else UITokens.INK
	)
	var chip := cell["chip"] as PanelContainer
	var chip_label := chip.get_child(0) as Label
	chip_label.text = str(cell["cost_text"])
	var ink := PoolReadout.hue(&"mana")
	var border := UITokens.BORDER if (free or dim) else ink
	var text_color := UITokens.INK_MUTED if free else (UITokens.INK_DISABLED if dim else ink)
	(chip.get_theme_stylebox("panel") as StyleBoxFlat).border_color = border
	chip_label.add_theme_color_override("font_color", text_color)
