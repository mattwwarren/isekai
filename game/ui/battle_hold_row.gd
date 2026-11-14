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

const BUTTON_WIDTH_PX := 110.0
const BUTTON_HEIGHT_PX := 38.0
const TOGGLE_TEXT := "Hold [H]"

var _selector: InfusionSelector
var _button: Button
var _preview: Label


## Builds the toggle and the preview into `row`. `on_toggled` runs after the flag flips, so
## the panel can refresh.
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
	_preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preview.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(_preview)


## Syncs the toggle to the selector, the enable state to the turn, and the preview line.
func refresh(player: PlayerActor, enabled: bool) -> void:
	_button.set_pressed_no_signal(_selector.is_holding())
	_button.disabled = not enabled
	var preview_on := FirePreview.available(player)
	_preview.visible = preview_on
	if preview_on:
		_preview.text = FirePreview.line(FirePreview.read(player), _selector.is_holding())


func _on_pressed(on_toggled: Callable) -> void:
	_selector.toggle_hold()
	_button.set_pressed_no_signal(_selector.is_holding())
	on_toggled.call()
