class_name ArmedScreen
extends ModalFrame

## The armed list on the offered body's own screen (RFC 0016 B2): every skill the
## body holds, the armed ones first in fire order, with Arm, Disarm, Up and Down
## buttons and Prev and Next paging. A tap-only layout: touch cannot drag or
## scroll a modal, so reordering is a button (D-INPUT).
##
## The screen decides nothing. Each press builds the whole new list and sends it
## through `RunArmed`: applied at once on the authority, or sent as one request
## to the host from a remote body. The reply carries the run snapshot, so after a
## refusal the screen shows the authority's list, not its own guess.
##
## It opens from the desktop key (`armed_menu`) or the touch circle, and closes on
## the same key, Esc or its Close button. It closes by itself the frame a fight
## starts, or when its body stops being eligible, and never opens over another
## modal. While it is open the player is frozen (`PlayerActor`), as for the
## account screen.

const TITLE_TEXT := "Armed skills"
const COUNT_TEXT := "Armed %d of %d"
const PAGE_TEXT := "Page %d of %d"
const ARMED_LABEL := "Armed %d"
const NOT_ARMED_LABEL := "Not armed"
const ARM_TEXT := "Arm"
const DISARM_TEXT := "Disarm"
const UP_TEXT := "Up"
const DOWN_TEXT := "Down"
const PREV_TEXT := "Prev"
const NEXT_TEXT := "Next"
const CLOSE_TEXT := "Close"
const HINT_TEXT := "Press K or Esc to close. Up and Down set the order they fire in."
const NO_REPLY_TEXT := "The host has not answered. Press again."
const OFFLINE_TEXT := "The multiplayer connection is not active."

const PANEL_SIZE := Vector2(780.0, 600.0)
## The number of skill rows on one page, and the vertical pitch of one row.
const PAGE_SIZE := 4
const ROW_TOP_PX := 100.0
const ROW_HEIGHT_PX := 92.0
const MARGIN_PX := 28.0
const BUTTON_HEIGHT_PX := UITokens.BUTTON_HEIGHT_TOUCH
## The toggle action (`project.godot`), shared with the touch circle's label.
const TOGGLE_ACTION := "armed_menu"
## D-AUTH's stated maximum wait for a remote reply, in this screen's own physics
## ticks (D-SIM). Aliased from the false bottom, as the account screen does.
const REPLY_TICKS := BottomScreen.ANSWER_REPLY_TICKS

var arena: Arena = null
var player: PlayerActor = null

## A remote request is on its way and the buttons wait for its reply.
var _pending := false
var _ticks_waiting := 0
var _status := ""
var _page := 0
## The send, as a seam: a suite swaps in one that drops the request.
var _send: Callable
## Buttons by "<skill id>:<kind>" for the open page, so a test can press them.
var _buttons: Dictionary = {}
## The ledger array and the (armed ids, cap) signature the screen was last built from.
var _seen: Array = []
var _shown: Array = []


func _init() -> void:
	_send = _rpc_request


func _process(_delta: float) -> void:
	if not visible:
		return
	if not _eligible():
		close()
		return
	if not is_same(SkillLedger.skills, _seen) or _signature() != _shown:
		_rebuild()


## The bound on a lost remote reply, one tick at a time.
func _physics_process(_delta: float) -> void:
	if not _pending:
		return
	_ticks_waiting += 1
	if _ticks_waiting < REPLY_TICKS:
		return
	_pending = false
	_ticks_waiting = 0
	_status = NO_REPLY_TEXT
	if visible:
		_rebuild()


func _unhandled_input(input: InputEvent) -> void:
	if input.is_action_pressed(TOGGLE_ACTION) and toggle():
		get_viewport().set_input_as_handled()
		return
	if visible and input is InputEventKey and input.pressed and input.keycode == KEY_ESCAPE:
		close()
		get_viewport().set_input_as_handled()


## Opens the screen when it may open, closes it when it is open. True when the
## state changed.
func toggle() -> bool:
	if visible:
		close()
		return true
	return open()


func open() -> bool:
	if visible or not can_open():
		return false
	visible = true
	_rebuild()
	return true


## What may open the screen: the body is eligible and no other modal is open.
func can_open() -> bool:
	return _eligible() and not player.is_other_modal_open()


## Body and run state only: the rules that close an open screen as well.
func _eligible() -> bool:
	return (
		arena != null
		and player != null
		and is_instance_valid(player)
		and not player.is_dead
		and not player.is_downed
		and not player.is_game_over
		and arena.is_floor_loaded()
		and arena.run_state.is_active()
		and not arena.turn_controller.is_combat_for(player)
	)


func _reset_state() -> void:
	_backdrop = null
	_panel = null
	_buttons = {}
	_status = ""


func _panel_size() -> Vector2:
	return PANEL_SIZE


func _clamps_to_viewport_height() -> bool:
	return true


## The notice under the count: a refusal, the no-reply text, or nothing.
func status_text() -> String:
	return _status


func page() -> int:
	return _page


func page_count() -> int:
	return _page_count(_rows())


## The skill ids on the open page, in the order they are listed.
func row_ids() -> Array[String]:
	var ids: Array[String] = []
	for row: Dictionary in _page_rows(_rows()):
		ids.append(str(row["id"]))
	return ids


## The button for `skill_id`'s `kind` ("arm", "up" or "down") on the open page, or
## null when that row or button is not shown.
func button_for(skill_id: String, kind: String) -> Button:
	return _buttons.get("%s:%s" % [skill_id, kind]) as Button


func choose_arm(skill_id: String) -> bool:
	var ids := _armed_ids()
	if ids.has(skill_id) or ids.size() >= cap():
		return false
	ids.append(skill_id)
	return _submit(ids)


func choose_disarm(skill_id: String) -> bool:
	var ids := _armed_ids()
	if not ids.has(skill_id):
		return false
	ids.erase(skill_id)
	return _submit(ids)


## Moves an armed skill `delta` places (-1 up, +1 down) in fire order.
func choose_move(skill_id: String, delta: int) -> bool:
	var ids := _armed_ids()
	var index := ids.find(skill_id)
	var target := index + delta
	if index < 0 or target < 0 or target >= ids.size():
		return false
	var other: Variant = ids[target]
	ids[target] = skill_id
	ids[index] = other
	return _submit(ids)


func choose_page(delta: int) -> bool:
	if not visible:
		return false
	var target := clampi(_page + delta, 0, _page_count(_rows()) - 1)
	if target == _page:
		return false
	_page = target
	_rebuild()
	return true


## The authority's one list change, or a remote body's request for it. Refused
## before anything is sent when a request is already waiting for its reply.
func _submit(ids: Array) -> bool:
	if _pending or arena == null or player == null:
		return false
	if arena.is_multiplayer_authority():
		var reason := arena.run_armed.apply(player, ids)
		_status = "" if reason.is_empty() else RunArmed.refusal_text(reason, cap())
		_rebuild()
		return reason.is_empty()
	if not player._has_active_multiplayer_peer():
		_status = OFFLINE_TEXT
		_rebuild()
		return false
	_pending = true
	_ticks_waiting = 0
	_status = ""
	_send.call(player.actor_id, ids)
	_rebuild()
	return true


func _rpc_request(actor_id: String, ids: Array) -> void:
	arena.run_armed._request_armed_hand.rpc_id(1, actor_id, ids)


## The authority's reply has landed (the snapshot is already applied). An empty
## reason is accepted; otherwise the refusal reads on the status line.
func resolve(reason: String) -> void:
	_pending = false
	_ticks_waiting = 0
	_status = "" if reason.is_empty() else RunArmed.refusal_text(reason, cap())
	if visible:
		_rebuild()


func _armed_ids() -> Array:
	return ArmedHand.ids_for(arena.run_state.armed_hands, player.actor_id)


func _rows() -> Array[Dictionary]:
	return SkillReadout.armed_rows(player.actor_id, _armed_ids())


func cap() -> int:
	return ArmedCap.for_level(arena.run_state.level)


func _signature() -> Array:
	return [_armed_ids(), cap()]


func _page_count(rows: Array[Dictionary]) -> int:
	return maxi(1, ceili(rows.size() / float(PAGE_SIZE)))


func _page_rows(rows: Array[Dictionary]) -> Array[Dictionary]:
	var first := mini(_page * PAGE_SIZE, rows.size())
	var last := mini(first + PAGE_SIZE, rows.size())
	var shown: Array[Dictionary] = []
	shown.assign(rows.slice(first, last))
	return shown


func _rebuild() -> void:
	var panel := _rebuild_frame()
	_buttons = {}
	var rows := _rows()
	_page = clampi(_page, 0, _page_count(rows) - 1)
	_seen = SkillLedger.skills
	_shown = _signature()
	var armed_count := _armed_ids().size()
	var width := PANEL_SIZE.x - MARGIN_PX * 2.0

	var title := _title_label(TITLE_TEXT)
	title.clip_text = true
	title.position = Vector2(MARGIN_PX, 12.0)
	title.size = Vector2(width, 40.0)
	panel.add_child(title)
	_add_label(
		panel,
		"Count",
		COUNT_TEXT % [armed_count, cap()],
		UITokens.FONT_BODY,
		UITokens.INK,
		Rect2(MARGIN_PX, 54.0, 420.0, 20.0)
	)
	_add_label(
		panel,
		"Status",
		_status,
		UITokens.FONT_CAPTION,
		UITokens.INK_MUTED,
		Rect2(MARGIN_PX, 74.0, width, 20.0)
	)

	var row_index := 0
	for row: Dictionary in _page_rows(rows):
		_add_row(panel, row, armed_count, row_index)
		row_index += 1

	var paging_top := ROW_TOP_PX + float(PAGE_SIZE) * ROW_HEIGHT_PX
	var pages := _page_count(rows)
	_add_button(
		panel,
		Rect2(MARGIN_PX, paging_top, 100.0, BUTTON_HEIGHT_PX),
		PREV_TEXT,
		choose_page.bind(-1),
		_page == 0
	)
	_add_label(
		panel,
		"Page",
		PAGE_TEXT % [_page + 1, pages],
		UITokens.FONT_BODY,
		UITokens.INK,
		Rect2(MARGIN_PX + 120.0, paging_top + 10.0, 200.0, 24.0)
	)
	_add_button(
		panel,
		Rect2(PANEL_SIZE.x - MARGIN_PX - 100.0, paging_top, 100.0, BUTTON_HEIGHT_PX),
		NEXT_TEXT,
		choose_page.bind(1),
		_page >= pages - 1
	)

	_add_label(
		panel,
		"Hint",
		HINT_TEXT,
		UITokens.FONT_CAPTION,
		UITokens.INK_MUTED,
		Rect2(MARGIN_PX, paging_top + 52.0, width - 140.0, 20.0)
	)
	_add_button(
		panel,
		Rect2(PANEL_SIZE.x - MARGIN_PX - 120.0, paging_top + 48.0, 120.0, BUTTON_HEIGHT_PX),
		CLOSE_TEXT,
		close,
		false
	)


func _add_row(panel: ColorRect, row: Dictionary, armed_count: int, row_index: int) -> void:
	var skill_id := str(row["id"])
	var armed := bool(row["armed"])
	var order := int(row["order"])
	var top := ROW_TOP_PX + float(row_index) * ROW_HEIGHT_PX
	_add_label(
		panel,
		"",
		"%s  %s" % [row["name"], row["percent_text"]],
		UITokens.FONT_LABEL,
		UITokens.INK,
		Rect2(MARGIN_PX, top, 420.0, 22.0)
	)
	_add_label(
		panel,
		"",
		str(row["trigger_text"]),
		UITokens.FONT_CAPTION,
		UITokens.INK_MUTED,
		Rect2(MARGIN_PX, top + 22.0, 420.0, 18.0)
	)
	_add_label(
		panel,
		"",
		str(row["effects_text"]),
		UITokens.FONT_CAPTION,
		UITokens.INK_MUTED,
		Rect2(MARGIN_PX, top + 40.0, 420.0, 18.0)
	)
	_add_label(
		panel,
		"",
		str(row["cost_text"]),
		UITokens.FONT_CAPTION,
		UITokens.INK_MUTED,
		Rect2(MARGIN_PX, top + 58.0, 200.0, 18.0)
	)
	var order_text := ARMED_LABEL % order if armed else NOT_ARMED_LABEL
	_add_label(
		panel,
		"",
		order_text,
		UITokens.FONT_CAPTION,
		UITokens.INK,
		Rect2(MARGIN_PX + 210.0, top + 58.0, 210.0, 18.0)
	)

	var button_top := top + 24.0
	var full := not armed and armed_count >= cap()
	if armed:
		_add_button(
			panel,
			Rect2(470.0, button_top, 118.0, BUTTON_HEIGHT_PX),
			DISARM_TEXT,
			choose_disarm.bind(skill_id),
			_pending,
			skill_id,
			"arm"
		)
	else:
		_add_button(
			panel,
			Rect2(470.0, button_top, 118.0, BUTTON_HEIGHT_PX),
			ARM_TEXT,
			choose_arm.bind(skill_id),
			_pending or full,
			skill_id,
			"arm"
		)
	_add_button(
		panel,
		Rect2(600.0, button_top, 80.0, BUTTON_HEIGHT_PX),
		UP_TEXT,
		choose_move.bind(skill_id, -1),
		_pending or not armed or order <= 1,
		skill_id,
		"up"
	)
	_add_button(
		panel,
		Rect2(690.0, button_top, 80.0, BUTTON_HEIGHT_PX),
		DOWN_TEXT,
		choose_move.bind(skill_id, 1),
		_pending or not armed or order >= armed_count,
		skill_id,
		"down"
	)


func _add_label(
	panel: ColorRect, node_name: String, text: String, font_size: int, color: Color, rect: Rect2
) -> Label:
	var label := Label.new()
	if not node_name.is_empty():
		label.name = node_name
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.clip_text = true
	label.position = rect.position
	label.size = rect.size
	panel.add_child(label)
	return label


## A button at `rect`. With `skill_id` and `kind` it is recorded for `button_for`.
func _add_button(
	panel: ColorRect,
	rect: Rect2,
	text: String,
	press: Callable,
	disabled: bool,
	skill_id := "",
	kind := ""
) -> Button:
	var button := Button.new()
	button.text = text
	button.position = rect.position
	button.size = rect.size
	button.custom_minimum_size = Vector2(rect.size.x, BUTTON_HEIGHT_PX)
	button.disabled = disabled
	button.pressed.connect(press)
	panel.add_child(button)
	if not skill_id.is_empty():
		_buttons["%s:%s" % [skill_id, kind]] = button
	return button
