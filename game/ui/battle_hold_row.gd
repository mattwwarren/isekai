class_name BattleHoldRow
extends RefCounted

## The hold toggle and its one-line fire preview on the battle panel (RFC 0016 B3, D-HOLD).
## A region helper, built once into the row the panel hands it, like `BattleInfusionButtons`.
## Its refresh lifecycle is its own (a toggle state plus a preview line), so it does not
## share that helper's rebuild. No timers and no wall clock.
##
## The toggle works on every peer, guests included, since it is only an aim key. The preview
## line is shown only where `FirePreview.available` holds (R1): a remote guest sees the toggle
## and no preview line.
##
## The preview is not in the row (#1169): the bar's packer places it as a trail slot beside the
## row, so its changing text can never move the toggle. The panel adds `preview()` to itself.

const BUTTON_WIDTH_PX := 110.0
const BUTTON_HEIGHT_PX := 38.0
const TOGGLE_TEXT := "Hold [H]"

var _selector: InfusionSelector
var _button: Button
var _preview: Label
## The reason rows (#1172) and the state key they were read for. The verb probe is the costly
## part, and `refresh` runs every frame, so the rows are rebuilt only when the key moves.
var _why_rows: Array = []
var _why_key := ""


## Builds the toggle into `row` and the preview label beside it, unparented: `preview()`
## hands the label to the panel. `on_toggled` runs after the flag flips, so the panel can refresh.
func _init(row: HBoxContainer, selector: InfusionSelector, on_toggled: Callable) -> void:
	_selector = selector
	_button = Button.new()
	_button.name = "Hold"
	_button.text = TOGGLE_TEXT
	_button.toggle_mode = true
	_button.custom_minimum_size = Vector2(BUTTON_WIDTH_PX, BUTTON_HEIGHT_PX)
	_button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	_button.pressed.connect(_on_pressed.bind(on_toggled))
	row.add_child(_button)
	_preview = Label.new()
	_preview.name = "FirePreview"
	_preview.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_preview.clip_text = true
	_preview.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	# A Label ignores the mouse by default, which would never show the tooltip. PASS shows it
	# and still lets a click reach the bar.
	_preview.mouse_filter = Control.MOUSE_FILTER_PASS


## The preview label. The panel parents it; it is not in the toggle's row.
func preview() -> Label:
	return _preview


## Syncs the toggle to the selector, the enable state to the turn, and the preview line. With
## `room` and a `measure` (#1190) the line is fitted to `room` pixels; the tooltip stays full.
func refresh(player: PlayerActor, enabled: bool, room := -1.0, measure := Callable()) -> void:
	_button.set_pressed_no_signal(_selector.is_holding())
	_button.disabled = not enabled
	var preview_on := FirePreview.available(player)
	_preview.visible = preview_on
	if not preview_on:
		return
	var holding := _selector.is_holding()
	var rows: Array = [] if holding else _rows_for(player)
	_preview.text = FirePreview.fit_line(FirePreview.read(player), holding, rows, room, measure)
	_preview.tooltip_text = FirePreview.why_tooltip(rows)


## The reason rows for `player`, with the verb probe, rebuilt only when `_state_key` moves.
func _rows_for(player: PlayerActor) -> Array:
	var key := _state_key(player)
	if key != _why_key:
		_why_key = key
		_why_rows = FirePreview.why(player, true)
	return _why_rows


## What the rows depend on: the newest event (its id, and the ring's size), the mana pool, the
## body's turns, the held skills and their triggers, the armed hand and the body itself.
## The ring stops growing once full, so the newest id is what keeps the key moving then.
func _state_key(player: PlayerActor) -> String:
	var events := EventSink.events()
	var last_id := ""
	if not events.is_empty():
		last_id = str((events[-1] as Dictionary).get(ContractVocabulary.EVENT_ID_FIELD, ""))
	var held := PackedStringArray()
	for skill: Dictionary in SkillLedger.skills_for(player.actor_id):
		held.append("%s:%s" % [skill["id"], skill.get("trigger", "")])
	var armed: Variant = ArmedHand.armed_ids_for(player)
	var armed_text := "-" if armed == null else ",".join(PackedStringArray(armed))
	return (
		"%s|%d|%s|%d|%s|%s|%d"
		% [
			last_id,
			events.size(),
			player.mana_component.current,
			player.turns_taken,
			",".join(held),
			armed_text,
			player.get_instance_id(),
		]
	)


func _on_pressed(on_toggled: Callable) -> void:
	_selector.toggle_hold()
	_button.set_pressed_no_signal(_selector.is_holding())
	on_toggled.call()
