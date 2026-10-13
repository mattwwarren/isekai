class_name ConversationScreen
extends Control

## A local transcript surface. It owns no game state: submitting sends the
## player text to Arena, and only Arena's authority response is rendered here.
##
## The panel states its own wait bound (`REPLY_WAIT_TICKS`): the remote leg has
## silent drops that never reach `ConversationClient`, so the HTTP timeout alone
## cannot free it. Esc during the wait stays blocked; once the bound passes the
## panel is free again and Esc closes it.

## D-AUTH's stated maximum wait and fallback for every leg of the panel's wait,
## local and remote alike: 75 s at 60 Hz, which is
## `ConversationClient.ORACLE_CONVERSATION_TIMEOUT_S` plus 15 s for the two RPC
## legs. Counted in this screen's own physics ticks, as
## `BottomScreen.ANSWER_REPLY_TICKS` is, never a wall clock. Tuning, not contract.
const REPLY_WAIT_TICKS := 4500
const NO_REPLY_TEXT := "No answer came back. Try again."
const PANEL_SIZE := Vector2(760.0, 500.0)
const BACKDROP := Color(0.02, 0.02, 0.04, 0.82)
const PANEL_COLOR := Color(0.1, 0.11, 0.15, 0.98)
const MUTED_COLOR := Color(0.68, 0.72, 0.8, 1.0)
const PLAYER_COLOR := Color(0.72, 0.84, 1.0, 1.0)
const NPC_COLOR := Color(0.8, 0.92, 0.72, 1.0)

var arena: Arena = null
var player: PlayerActor = null

var _npc: NPCSquare = null
var _history: Array[Dictionary] = []
var _request_sequence := 0
var _pending_request_id := ""
var _ticks_waiting := 0
var _panel: ColorRect = null
var _transcript: VBoxContainer = null
var _input: LineEdit = null
var _send: Button = null
var _status: Label = null


func _ready() -> void:
	visible = false
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)


## The bound on a lost reply, one tick at a time.
func _physics_process(_delta: float) -> void:
	if not _awaiting_result():
		return
	_ticks_waiting += 1
	if _ticks_waiting < REPLY_WAIT_TICKS:
		return
	_ticks_waiting = 0
	_pending_request_id = ""
	_set_controls_disabled(false)
	_set_status(NO_REPLY_TEXT)


func open(target: NPCSquare, owner: PlayerActor) -> bool:
	if target == null or owner == null or not is_instance_valid(target):
		return false
	if _awaiting_result():
		return false
	if _npc != target:
		_history = []
	_npc = target
	player = owner
	visible = true
	_rebuild()
	return true


func close() -> void:
	visible = false
	_pending_request_id = ""
	_ticks_waiting = 0
	_npc = null
	_history = []


func is_open() -> bool:
	return visible


func submit_text() -> bool:
	if not visible or _npc == null or player == null or _awaiting_result():
		return false
	var message := _input.text.strip_edges() if _input != null else ""
	if message.is_empty() or message.length() > ConversationFlow.MAX_CONVERSATION_MESSAGE_LENGTH:
		_set_status("Write 1–%d characters." % ConversationFlow.MAX_CONVERSATION_MESSAGE_LENGTH)
		return false
	_request_sequence += 1
	_pending_request_id = "player-request:%d" % _request_sequence
	_ticks_waiting = 0
	_set_controls_disabled(true)
	_set_status("Waiting for %s…" % _npc.persona_name)
	if _input != null:
		_input.clear()
	if arena != null and arena.is_multiplayer_authority():
		if not arena.conversation_flow.begin_conversation(
			player, _npc, message, _pending_request_id
		):
			# The authority normally sends the rejection through the same result
			# path. This is a fallback for a local scene/test without a multiplayer
			# peer, where no RPC can deliver it later.
			if _pending_request_id == "player-request:%d" % _request_sequence:
				_pending_request_id = ""
				_set_controls_disabled(false)
				_set_status("The conversation could not start.")
		return true
	if arena == null:
		_pending_request_id = ""
		_set_controls_disabled(false)
		_set_status("No arena is connected.")
		return false
	if not player._has_active_multiplayer_peer():
		_pending_request_id = ""
		_set_controls_disabled(false)
		_set_status("The multiplayer connection is not active.")
		return false
	arena.conversation_flow.request_conversation.rpc_id(
		1, player.actor_id, _npc.actor_id, message, _pending_request_id
	)
	return true


func receive_result(
	request_id: String,
	persona_id: String,
	_persona_name: String,
	response: String,
	history: Array,
	reason: String
) -> void:
	if not visible or request_id != _pending_request_id:
		return
	_pending_request_id = ""
	_ticks_waiting = 0
	_set_controls_disabled(false)
	if not reason.is_empty():
		_set_status(reason)
		return
	if _npc == null or (not persona_id.is_empty() and _npc.persona_id != persona_id):
		_set_status("The NPC is no longer in this room.")
		return
	var copied: Array[Dictionary] = []
	for entry: Variant in history:
		if entry is Dictionary:
			copied.append(
				{"role": String(entry.get("role", "")), "content": String(entry.get("content", ""))}
			)
	if copied.is_empty() and not response.is_empty():
		copied = _history.duplicate(true)
		copied.append({"role": "npc", "content": response})
	_history = copied
	_rebuild_transcript()
	_set_status("Your turn.")
	if _input != null:
		_input.grab_focus()


func _unhandled_input(input: InputEvent) -> void:
	if not visible or not input is InputEventKey or not (input as InputEventKey).pressed:
		return
	var key := (input as InputEventKey).physical_keycode
	if key == KEY_ESCAPE and not _awaiting_result():
		close()
		get_viewport().set_input_as_handled()
	elif key == KEY_ENTER and _input != null and _input.has_focus():
		submit_text()
		get_viewport().set_input_as_handled()


func _fit_viewport() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	if _panel != null:
		_panel.position = (size - PANEL_SIZE) * 0.5


func _rebuild() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_panel = null
	_transcript = null
	_input = null
	_send = null
	_status = null

	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = BACKDROP
	backdrop.size = size
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	_panel = ColorRect.new()
	_panel.name = "Panel"
	_panel.color = PANEL_COLOR
	_panel.size = PANEL_SIZE
	_panel.position = (size - PANEL_SIZE) * 0.5
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_panel)

	var title := _label(
		_npc.persona_name if not _npc.persona_name.is_empty() else "NPC", 28, NPC_COLOR
	)
	title.position = Vector2(28.0, 18.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 38.0)
	_panel.add_child(title)

	var persona := _label(_npc.persona_text, 14, MUTED_COLOR)
	persona.position = Vector2(28.0, 58.0)
	persona.size = Vector2(PANEL_SIZE.x - 56.0, 42.0)
	persona.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_panel.add_child(persona)

	var scroll := ScrollContainer.new()
	scroll.name = "TranscriptScroll"
	scroll.position = Vector2(28.0, 108.0)
	scroll.size = Vector2(PANEL_SIZE.x - 56.0, 270.0)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_panel.add_child(scroll)
	_transcript = VBoxContainer.new()
	_transcript.name = "Transcript"
	_transcript.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_transcript.add_theme_constant_override("separation", 8)
	scroll.add_child(_transcript)
	_rebuild_transcript()

	_input = LineEdit.new()
	_input.name = "Message"
	_input.placeholder_text = "Say something…"
	_input.position = Vector2(28.0, 394.0)
	_input.size = Vector2(PANEL_SIZE.x - 150.0, 38.0)
	_input.max_length = ConversationFlow.MAX_CONVERSATION_MESSAGE_LENGTH
	_input.text_submitted.connect(func(_text: String) -> void: submit_text())
	_panel.add_child(_input)

	_send = Button.new()
	_send.name = "Send"
	_send.text = "Send"
	_send.position = Vector2(PANEL_SIZE.x - 106.0, 394.0)
	_send.size = Vector2(78.0, 38.0)
	_send.pressed.connect(submit_text)
	_panel.add_child(_send)

	_status = _label("Your turn.", 13, MUTED_COLOR)
	_status.position = Vector2(28.0, 440.0)
	_status.size = Vector2(PANEL_SIZE.x - 56.0, 24.0)
	_panel.add_child(_status)

	var hint := _label("Enter sends  •  Esc closes", 12, MUTED_COLOR)
	hint.position = Vector2(PANEL_SIZE.x - 210.0, 440.0)
	hint.size = Vector2(182.0, 24.0)
	_panel.add_child(hint)
	_input.grab_focus()


func _rebuild_transcript() -> void:
	if _transcript == null:
		return
	for child in _transcript.get_children():
		_transcript.remove_child(child)
		child.queue_free()
	if _history.is_empty():
		var empty := _label("The room is quiet. Begin the conversation.", 15, MUTED_COLOR)
		empty.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		_transcript.add_child(empty)
		return
	for entry: Dictionary in _history:
		var role := String(entry.get("role", ""))
		var speaker := "You" if role == "player" else (_npc.persona_name if _npc != null else "NPC")
		var color := PLAYER_COLOR if role == "player" else NPC_COLOR
		var line := _label("%s: %s" % [speaker, entry.get("content", "")], 15, color)
		line.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		line.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_transcript.add_child(line)


func _awaiting_result() -> bool:
	return not _pending_request_id.is_empty()


func _set_controls_disabled(disabled: bool) -> void:
	if _input != null:
		_input.editable = not disabled
	if _send != null:
		_send.disabled = disabled


func _set_status(text: String) -> void:
	if _status != null:
		_status.text = text


func _label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
