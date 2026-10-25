class_name OriginScreen
extends Control

## The First Loan (docs/lore/0001-the-one-truth.md), asked once at the mouth of
## the Descent and never again in a run.
##
## Two questions in sequence rather than two columns: the leaning first, because
## it is the shape of the body, and the borrowed rite second, because it is a
## figure someone else made in a body like it. The pair is applied as one
## decision — a leaning without a rite is not a legal answer.
##
## Deliberately the opposite register to `IntroSequence`: lit, plain, and
## visibly a piece of UI. The world speaks on the card; the game speaks here.

enum Step { LEANING, RITE }

const PANEL_SIZE := Vector2(780.0, 470.0)
const BACKDROP := Color(0.02, 0.02, 0.03, 0.88)
const PANEL_COLOR := Color(0.1, 0.11, 0.14, 0.99)
const ACCENT := Color(0.84, 0.79, 0.62, 1.0)
const MUTED := Color(0.7, 0.69, 0.72, 1.0)
const ROW_HEIGHT := 44.0
const ROW_STEP := 48.0

var arena: Arena = null
var player: PlayerActor = null

var _step := Step.LEANING
var _leaning_id := ""
var _buttons: Dictionary = {}
var _status_label: Label = null
var _status_override := ""
var _awaiting_result := false
var _backdrop: ColorRect = null
var _panel: ColorRect = null
var _ui_scale := 1.0


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)


func open(owner: PlayerActor) -> void:
	player = owner
	_step = Step.LEANING
	_leaning_id = ""
	_status_override = ""
	_awaiting_result = false
	visible = true
	_rebuild()


func close() -> void:
	visible = false
	_buttons.clear()
	_status_label = null
	_backdrop = null
	_panel = null
	_status_override = ""
	_awaiting_result = false


func is_open() -> bool:
	return visible


## The ids offered at the current step, in catalog order. The screen never
## samples or shuffles: a loan is the same offer for every descender, and the
## run's own randomness starts once the player is moving.
func choices() -> Array:
	if _step == Step.LEANING:
		return OriginCatalog.leanings()
	return OriginCatalog.rites()


## Takes one id at the current step. The leaning only advances the screen; the
## rite is what actually spends the decision, so nothing is applied until both
## halves are in hand.
func choose(choice_id: String) -> bool:
	if (
		not visible
		or _awaiting_result
		or arena == null
		or player == null
		or not _buttons.has(choice_id)
	):
		return false
	if _step == Step.LEANING:
		_leaning_id = choice_id
		_step = Step.RITE
		_status_override = ""
		_rebuild()
		return true
	if not arena.is_multiplayer_authority():
		if not player._has_active_multiplayer_peer():
			_status_override = "The multiplayer connection is not active."
			if _status_label != null:
				_status_label.text = _status_text()
			return false
		_awaiting_result = true
		_status_override = "The host is accepting your starting skill…"
		if _status_label != null:
			_status_label.text = _status_text()
		_set_buttons_disabled(true)
		arena.run_state._request_origin_choice.rpc_id(1, player.actor_id, _leaning_id, choice_id)
		return true
	if not arena.run_state.choose_origin(player, _leaning_id, choice_id):
		_status_override = "That loan is no longer on offer."
		if _status_label != null:
			_status_label.text = _status_text()
		return false
	close()
	return true


func resolve_choice(accepted: bool, message: String = "") -> void:
	if not visible or not _awaiting_result:
		return
	if accepted:
		close()
		return
	_awaiting_result = false
	_status_override = (
		message if not message.is_empty() else "That starting skill is no longer available."
	)
	_rebuild()


## Back to the leaning. Offered because the second question is the one a player
## needs the first answer in mind for, and re-reading it should not cost a run.
func back() -> bool:
	if not visible or _awaiting_result or _step == Step.LEANING:
		return false
	_step = Step.LEANING
	_leaning_id = ""
	_status_override = ""
	_rebuild()
	return true


## Marks an event handled only when this screen actually consumed it. Doing it
## unconditionally is what turns a refused loan into a soft lock: this screen is
## the last local layer attached, so it sees `1`-`9` before `LevelUpScreen` and
## the downed panel do, and swallowing a digit it did nothing with would leave
## those screens unanswerable.
##
## An auto-repeat echo is not a press, for the reason `IntroSequence` says: the
## loan is two answers taken once per run, and a held `1` would otherwise spend
## both halves before the key came back up.
func _unhandled_input(input: InputEvent) -> void:
	if not visible or not input is InputEventKey:
		return
	var key_event := input as InputEventKey
	if not key_event.pressed or key_event.is_echo():
		return
	var key := key_event.physical_keycode
	if key == KEY_BACKSPACE:
		if back():
			get_viewport().set_input_as_handled()
		return
	if key < KEY_1 or key > KEY_9:
		return
	var ids: Array = _buttons.keys()
	var index := key - KEY_1
	if index < 0 or index >= ids.size():
		return
	if choose(String(ids[index])):
		get_viewport().set_input_as_handled()


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	_ui_scale = UIScale.factor_for_viewport(size)
	if _backdrop != null:
		_backdrop.size = size
	if _panel != null:
		_panel.position = UIScale.centered_panel_position(size, PANEL_SIZE, _ui_scale)
		_panel.scale = Vector2.ONE * _ui_scale


func _rebuild() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_buttons.clear()

	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = BACKDROP
	backdrop.size = size
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)
	_backdrop = backdrop

	var panel := ColorRect.new()
	panel.name = "Panel"
	panel.color = PANEL_COLOR
	panel.size = PANEL_SIZE
	panel.position = UIScale.centered_panel_position(size, PANEL_SIZE, _ui_scale)
	panel.scale = Vector2.ONE * _ui_scale
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(panel)
	_panel = panel

	var title := _label("The First Loan", 30, ACCENT)
	title.position = Vector2(28.0, 18.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 42.0)
	panel.add_child(title)

	var explanation := _label(_prompt_text(), 16, MUTED)
	explanation.position = Vector2(28.0, 62.0)
	explanation.size = Vector2(PANEL_SIZE.x - 56.0, 46.0)
	explanation.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(explanation)

	_status_label = _label(_status_text(), 13, MUTED)
	_status_label.position = Vector2(28.0, 112.0)
	_status_label.size = Vector2(PANEL_SIZE.x - 56.0, 22.0)
	panel.add_child(_status_label)

	var y := 144.0
	for choice: Dictionary in choices():
		var id := String(choice.get("id", ""))
		var button := Button.new()
		button.name = "Choice_%s" % id.replace(":", "_")
		button.text = _choice_text(choice, id)
		button.clip_text = false
		button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		button.position = Vector2(28.0, y)
		button.size = Vector2(PANEL_SIZE.x - 56.0, ROW_HEIGHT)
		button.pressed.connect(choose.bind(id))
		panel.add_child(button)
		_buttons[id] = button
		y += ROW_STEP
	_set_buttons_disabled(_awaiting_result)

	var hint := "Press 1–%d or click." % maxi(1, _buttons.size())
	if _step == Step.RITE:
		hint += "   Backspace goes back to the body."
	var footer := _label(hint, 13, MUTED)
	footer.position = Vector2(28.0, PANEL_SIZE.y - 34.0)
	footer.size = Vector2(PANEL_SIZE.x - 56.0, 22.0)
	panel.add_child(footer)


## The card for one answer: its name, then what choosing it does (#771). A
## leaning reads as its upgrade's own one-line description and a rite as its
## effects line, so both cards use the vocabulary the level-up menu does. The
## in-world flavor stays in the catalog; D-CARD keeps this screen plain. With
## nothing to say, the card is the name alone.
func _choice_text(choice: Dictionary, id: String) -> String:
	var title := String(choice.get("name", id))
	var detail := ""
	if _step == Step.LEANING:
		detail = _upgrade_description(String(choice.get("upgrade", "")))
	else:
		detail = EffectsSummary.summarize_skill(choice)
	return title if detail.is_empty() else "%s  —  %s" % [title, detail]


## The `RunUpgrades.UPGRADE_DEFS` description for `upgrade_id`, or "" for an id
## this build does not have.
static func _upgrade_description(upgrade_id: String) -> String:
	for definition: Dictionary in RunUpgrades.UPGRADE_DEFS:
		if String(definition["id"]) == upgrade_id:
			return String(definition.get("description", ""))
	return ""


func _prompt_text() -> String:
	if _step == Step.LEANING:
		return "We have nothing of yours to read yet. Take the shape of a body one of us had."
	return (
		"And one figure, still carrying the name of whoever made it. "
		+ "It is not yours. Use it until it is."
	)


func _status_text() -> String:
	if not _status_override.is_empty():
		return _status_override
	if _step == Step.LEANING:
		return "Step 1 of 2   •   the body"
	var leaning := OriginCatalog.leaning_for(_leaning_id)
	return "Step 2 of 2   •   the figure   •   %s" % String(leaning.get("name", _leaning_id))


func _set_buttons_disabled(disabled: bool) -> void:
	for button: Button in _buttons.values():
		button.disabled = disabled


func _label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
