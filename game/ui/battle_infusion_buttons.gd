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
## Four buttons fill one 844 px line (4 * 200 + 3 * 8 = 824), a fifth does not fit.
const PER_LINE := 4
## Three held types at most, so three lines; enough for every social verb of each.
const LINES := 3
const MAX_BUTTONS := PER_LINE * LINES

## The four social verbs in their panel order. Strike is shown on its own with Talk closed.
const SOCIAL_VERBS := [
	VerbParams.PERSUADE,
	VerbParams.INTIMIDATE,
	VerbParams.DECEIVE,
	VerbParams.SOOTHE,
]

var _flow: HFlowContainer
var _buttons: Dictionary
var _choose: Callable
var _shown := ""
## The buttons this region put in the shared map, by key, so a rebuild removes
## exactly its own and never a sibling's.
var _owned: Dictionary = {}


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
	return SOCIAL_VERBS if talk_open else [VerbParams.STRIKE]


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
	_flow.add_child(button)


## Drops every button this region owns: out of the shared map and off the container
## at once, so a stale key cannot stay enabled and a rebuilt key cannot collide.
func _clear() -> void:
	for key: String in _owned:
		var button: Button = _owned[key]
		_buttons.erase(key)
		_flow.remove_child(button)
		button.queue_free()
	_owned.clear()
