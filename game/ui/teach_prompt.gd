class_name TeachPrompt
extends Control

## The one line that says a fight is over and a lesson is available: a yielded or
## following NPC is the game's only skill-without-a-strike, and nothing on screen
## ever said so.
##
## What it must never do is advertise a key that does nothing. T routes through
## `PlayerActor.open_conversation()`, which reaches only a persona-bearing
## `NPCSquare` inside `ConversationFlow.CONVERSATION_RANGE_PX`, and refuses
## outright while `PlayerActor.can_open_conversation()` says combat is still
## open — so this asks `nearest_conversation_target()` and
## `can_open_conversation()` itself rather than re-deriving that eligibility,
## and then adds the one thing neither query cares about: that the body is
## standing broken rather than fighting or leaving. A bare hostile square can
## yield all it likes; T can never reach it, and so neither can this. Nor can
## it reach a yielded NPC while another hostile keeps the fight open.

const PROMPT_MARGIN_PX := 20.0
const PROMPT_FONT_SIZE := 16
const PROMPT_COLOR := Color(0.92, 0.88, 0.62, 1.0)

var player: PlayerActor = null
## Touch mode supplies its own action surface, so a keyboard prompt on it would
## name a key the player does not have.
var touch_controls_active := false

var _label: Label = null

## Local countdown per npc id, the same shape `AttentionLine` keeps for
## `observed_by`: `Actor.will_break_until_ms` is meaningful only on the
## process that wrote it (see `Actor.is_will_broken()`), so this process
## tracks its own deadline instead of comparing that field to its own clock.
## Keyed by npc actor id rather than held as a single field — the nearest
## conversation target can flip between two different broken npcs frame to
## frame.
var _break_raw_seen: Dictionary = {}
var _break_until_ms: Dictionary = {}


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)
	_build()


func _process(_delta: float) -> void:
	if (
		touch_controls_active
		or player == null
		or player.screens.is_conversation_screen_open()
		or not player.can_open_conversation()
	):
		visible = false
		return
	var npc := player.nearest_conversation_target()
	if npc == null or not _is_standing_broken(npc):
		visible = false
		return
	_label.text = "%s can be taught — press T" % _display_name(npc)
	visible = true


func prompt_text() -> String:
	return "" if _label == null else _label.text


## Yield and follow only. Flee, extract and betray are bodies leaving the room,
## and a prompt on one would outlive the chance it names.
##
## `npc.will_break_until_ms` is read only to notice *that* a fresh break
## landed (any change is treated as one), never compared against this
## process's own clock — the local deadline seeded from
## `SocialParams.standing_break_duration_ms()` is what actually gates.
func _is_standing_broken(npc: NPCSquare) -> bool:
	if npc.will_break_state.is_empty():
		_break_raw_seen.erase(npc.actor_id)
		_break_until_ms.erase(npc.actor_id)
		return false
	if _break_raw_seen.get(npc.actor_id) != npc.will_break_until_ms:
		_break_raw_seen[npc.actor_id] = npc.will_break_until_ms
		var duration := SocialParams.standing_break_duration_ms(
			npc.will_break_state, npc.verb_controller.social_params
		)
		_break_until_ms[npc.actor_id] = Time.get_ticks_msec() + duration
	return npc.is_standing_break_active(int(_break_until_ms.get(npc.actor_id, 0)))


static func _display_name(npc: NPCSquare) -> String:
	return "This one" if npc.persona_name.is_empty() else npc.persona_name


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	if _label != null:
		_label.position = Vector2(PROMPT_MARGIN_PX, PROMPT_MARGIN_PX)
		_label.size = Vector2(size.x - PROMPT_MARGIN_PX * 2.0, 24.0)


func _build() -> void:
	_label = Label.new()
	_label.name = "Prompt"
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.add_theme_font_size_override("font_size", PROMPT_FONT_SIZE)
	_label.add_theme_color_override("font_color", PROMPT_COLOR)
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	add_child(_label)
	_fit_viewport()
