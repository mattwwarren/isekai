class_name BattleInfusionButtons
extends RefCounted

## The infused buttons of the battle panel (RFC 0015 B3). They live in one fixed
## region under the action rows and show what the body holds right now: with Talk
## closed, each held type's strike; with Talk open, each held type's four social
## verbs, one line per type. `sync` is called on every refresh, so a skill granted
## mid-fight appears on the next frame, and it rebuilds only when the held types or
## Talk change.
##
## A press goes through `choose` into `PlayerActor.request_battle_action`, the same
## resolver the plain buttons use, so there is no second authority. The client's
## choice is only a request; the authority re-checks it against its own ledger.

const BUTTON_WIDTH_PX := 200.0
const BUTTON_HEIGHT_PX := 38.0
## The infused region's line, pinned apart from the panel's width (RFC 0018 H4 widened the panel
## for the main row's chips). Four buttons fill it (4 * 200 + 3 * 8 = 824), a fifth would need
## 1032 and does not fit.
const LINE_WIDTH_PX := 844.0
const PER_LINE := 4
## Three held types at most, so three lines; enough for every social verb of each.
const LINES := 3
const MAX_BUTTONS := PER_LINE * LINES
## The affordability hint (RFC 0015 B3, #1012): an infused row whose mana cannot cover
## the infusion may roll red. It stays pressable. The copy names no pool, because a
## body-short press rolls against body and that case is not hinted.
const HINT_MARK := " !"
const HINT_TOOLTIP := "not enough mana to infuse: this press may roll red"
const HINT_COLOR := BreakStatus.STATUS_COLOR
const HINT_COLOR_SLOTS := ["font_color", "font_hover_color", "font_focus_color"]

var _flow: HFlowContainer
var _buttons: Dictionary
var _choose: Callable
var _shown := ""
## The buttons this region put in the shared map, by key, so a rebuild removes
## exactly its own and never a sibling's.
var _owned: Dictionary = {}
## key -> [verb, damage_type], so a hint refresh can rebuild a row's label.
var _rows: Dictionary = {}
## key -> whether the hint is applied now. Applied only on a change, so the theme is
## not re-notified on every refresh.
var _hinted: Dictionary = {}


## `flow` is the container the buttons join, `buttons` the panel's shared key-to-button
## map (infused keys join it, so the existing enable/disable loop covers them), and
## `choose` a `Callable(verb, damage_type)`.
func _init(flow: HFlowContainer, buttons: Dictionary, choose: Callable) -> void:
	_flow = flow
	_buttons = buttons
	_choose = choose


## Brings the buttons in line with `types` and Talk. Idempotent: a call that changes
## neither rebuilds nothing.
func sync(types: Array, talk_open: bool) -> void:
	var shown := "%s|%s" % [str(types), str(talk_open)]
	if shown == _shown:
		return
	_shown = shown
	_clear()
	for damage_type: String in types:
		for verb: String in _verbs_for(talk_open):
			_add(verb, damage_type)


## The verbs an infused row shows: the strike while Talk is closed, the four social
## verbs while it is open.
static func _verbs_for(talk_open: bool) -> Array:
	return Infusion.SOCIAL_VERBS if talk_open else [VerbParams.STRIKE]


func _add(verb: String, damage_type: String) -> void:
	var key := Infusion.button_key(verb, damage_type)
	var button := Button.new()
	button.name = key
	button.text = Infusion.label(verb, damage_type)
	button.custom_minimum_size = Vector2(BUTTON_WIDTH_PX, BUTTON_HEIGHT_PX)
	button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	button.pressed.connect(_choose.bind(verb, damage_type))
	_buttons[key] = button
	_owned[key] = button
	_rows[key] = [verb, damage_type]
	_flow.add_child(button)
	# An infused row is still its verb, so it carries the verb's mark, not a type's: the damage
	# type is stroke texture, which RFC 0018 places in its second block.
	VerbMarkButton.attach(button, verb)
	# The cost chips go on after the mark: body over mana, and no cooldown chip, since the plain
	# button of the same verb is on screen at the same time and carries it.
	VerbCostChip.attach(button, verb, true)


## Writes each owned row's cost chips: the body cost and the mana the infusion adds.
func refresh_chips(player: PlayerActor) -> void:
	for key: String in _rows:
		var row: Array = _rows[key]
		VerbCostChip.refresh(_owned[key], VerbCostReadout.read(player, row[0], true))


## Applies the mana hint to every owned row. Runs on every panel refresh, since mana
## moves without any change of held types or Talk, which `sync` alone would not see.
func refresh_hints(player: PlayerActor) -> void:
	for key: String in _rows:
		var row: Array = _rows[key]
		var short := player != null and InfusionRequest.short_on_mana(player, row[0])
		if _hinted.get(key, false) == short:
			continue
		_hinted[key] = short
		var button: Button = _owned[key]
		button.text = Infusion.label(row[0], row[1]) + (HINT_MARK if short else "")
		button.tooltip_text = HINT_TOOLTIP if short else ""
		for slot: String in HINT_COLOR_SLOTS:
			if short:
				button.add_theme_color_override(slot, HINT_COLOR)
			else:
				button.remove_theme_color_override(slot)


## Drops every button this region owns: out of the shared map and off the container
## at once, so a stale key cannot stay enabled and a rebuilt key cannot collide.
func _clear() -> void:
	for key: String in _owned:
		var button: Button = _owned[key]
		_buttons.erase(key)
		_flow.remove_child(button)
		VerbMarkButton.release(button)
		VerbCostChip.release(button)
		button.queue_free()
	_owned.clear()
	_rows.clear()
	_hinted.clear()
