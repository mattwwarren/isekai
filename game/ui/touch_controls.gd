class_name TouchControls
extends Control

## The mobile input adapter. It draws a lower-corner control surface, translates
## touch gestures into the existing InputMap actions, and keeps the world
## simulation unaware of whether those actions came from keys or a thumb.
##
## This is a Control under a CanvasLayer rather than a second verb controller:
## `PlayerActor` still polls the same actions and asks the same authority RPC to
## resolve them. The only state that does not fit an Input action is the current
## strike aim, which the player reads when it updates its replicated facing.

const STICK_RADIUS_PX := 144.0
const STICK_DEAD_ZONE_PX := 18.0
## A thumb held this far out is an intentional sprint rather than a walk.
const STICK_SPRINT_THRESHOLD := 0.78
const STICK_EDGE_MARGIN_PX := 56.0

## The mobile movement surface is a D-pad, and every press is one 32px board
## step requested of the turn resolver (D-INPUT).
const TURN_MOVE_BUTTON_RADIUS_PX := 54.0
const TURN_MOVE_BUTTON_OFFSET_PX := 82.0

const BUTTON_RADIUS_PX := 60.0
const BUTTON_HIT_MARGIN_PX := 18.0
const BUTTON_GAP_PX := 24.0
const BUTTON_EDGE_MARGIN_PX := 60.0
const BUTTON_BOTTOM_MARGIN_PX := 40.0
## Android's gesture handle can remain over an immersive window. Keep the
## bottom row above a conservative fallback even when the platform reports no
## safe-area inset; `_display_safe_insets()` supplies the exact inset when it
## is available.
const GESTURE_GUARD_PX := 84.0
const BUTTON_COLUMNS := 4
const LABEL_FONT_SIZE := UITokens.FONT_LABEL

const BUTTON_ACTIONS := [
	"strike",
	"observe",
	"dodge",
	"block",
	"jump",
	"talk",
	"social_menu",
	"build_menu",
	"warp_menu",
	"crouch",
	"sneak",
	TouchArmedEntry.ACTION,
]
const COMBAT_BUTTON_ACTIONS := [
	"strike",
	"observe",
	"dodge",
	"block",
	"jump",
	"social_menu",
]
## A downed body's whole touch surface: the five panel options in the panel's own
## order, so button N and number key N are the same option (D-INPUT). Five wrap
## onto a second row of `BUTTON_COLUMNS`.
const DOWNED_BUTTON_ACTIONS := DownedResolver.OPTIONS
## The action panel's Answer button on the touch surface (D-INPUT): spends the
## turn standing up a downed ally whose call-out is open (D-ORDER). Appended to
## the combat buttons only while there is one to answer.
const ANSWER_ACTION := BattleActionMenu.ANSWER_ACTION
const TURN_MOVE_ACTIONS := ["move_up", "move_left", "move_right", "move_down"]
const TURN_MOVE_LABELS := {
	"move_up": "↑",
	"move_left": "←",
	"move_right": "→",
	"move_down": "↓",
}
const BUTTON_LABELS := {
	"strike": "Strike",
	"observe": "Observe",
	"jump": "Jump",
	"dodge": "Dodge",
	"block": "Block",
	"talk": "Talk",
	"social_menu": "Social",
	"build_menu": "Build",
	"warp_menu": "Warp",
	"crouch": "Crouch",
	"sneak": "Sneak",
	"struggle": "Struggle",
	"aggress": "Aggress",
	"escape": "Escape",
	"call_out": "Call out",
	"let_go": "Let go",
	ANSWER_ACTION: "Answer",
	TouchInfusion.ACTION: "Infuse",
	TouchHold.ACTION: "Hold",
	TouchArmedEntry.ACTION: TouchArmedEntry.LABEL,
}
const SOCIAL_ACTIONS := ["persuade", "intimidate", "deceive", "soothe"]
## The downed payer row's fixed labels; a skill entry is labelled by its name,
## cut to fit a button.
const DOWNED_SOURCE_LABELS := {
	ContractLinkChecks.PAID_WITH_DEFAULT: "max HP",
	ContractLinkChecks.PAID_WITH_SCAR: "scar",
}
const DOWNED_SOURCE_LABEL_CHARS := 10
const STICK_ACTIONS := ["move_up", "move_down", "move_left", "move_right", "sprint"]
const TOGGLE_ACTIONS := ["crouch", "sneak"]
const LOCAL_MENU_ACTIONS := ["build_menu", "warp_menu", TouchArmedEntry.ACTION]

const STICK_BASE_COLOR := UITokens.TOUCH_STICK_BASE
const STICK_RING_COLOR := UITokens.TOUCH_RING
const BUTTON_COLOR := UITokens.TOUCH_BUTTON
const BUTTON_ACTIVE_COLOR := UITokens.TOUCH_BUTTON_ACTIVE
const BUTTON_RING_COLOR := UITokens.TOUCH_RING
const BUTTON_TEXT_COLOR := UITokens.TOUCH_TEXT
const BUTTON_TEXT_SHADOW_COLOR := UITokens.TOUCH_TEXT_SHADOW

var player: PlayerActor = null
## The action row's and the keep row's pages and swipe holders on a phone (#1194).
var row_pager := TouchPager.new()
var keep_pager := TouchPager.new()

var _stick_index := -1
var _stick_vector := Vector2.ZERO
var _last_stick_direction := Vector2.ZERO
var _button_touches: Dictionary = {}
var _turn_move_touches: Dictionary = {}
var _social_touches: Dictionary = {}
var _toggle_states := {"crouch": false, "sneak": false}
var _social_menu_open := false
## The payer a downed option is asked with (D-SACRIFICE): the ceiling until a
## tap on the payer row picks a scar or a named skill.
var _downed_source := ContractLinkChecks.PAID_WITH_DEFAULT
var _downed_skill_id := ""
var _keep := DownedKeepRow.new()
var _turn_feedback := ""
var _turn_feedback_until_ms := 0
var _aim_pointers: Dictionary = {}
var _aim_pointer_index := -1
var _modal_was_active := false
var _safe_insets := Vector4.ZERO
var _touch_surface_enabled := false
var _combat_controls_active := false
## The armed infused type for the next strike or social press (RFC 0015 B3, #1012).
var _infusion := InfusionSelector.new()


## The desktop override is deliberately a user argument, not an editor or
## project setting, so a normal desktop launch remains unchanged.
static func should_show(touchscreen_available: bool, args: PackedStringArray) -> bool:
	return touchscreen_available or args.has("--touch")


func _ready() -> void:
	visible = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	_touch_surface_enabled = should_show(
		DisplayServer.is_touchscreen_available(), OS.get_cmdline_user_args()
	)
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)
	queue_redraw()


func _process(_delta: float) -> void:
	var combat_controls_active := _is_turn_based_combat()
	if combat_controls_active != _combat_controls_active:
		reset_inputs()
	_combat_controls_active = combat_controls_active
	if _social_menu_open and not _can_choose_turn_action():
		_social_menu_open = false
	# A skill sacrificed to zero leaves the row, and standing up empties it; either
	# way the choice falls back to the ceiling rather than naming a stale payer.
	if not _downed_source_actions().has(_downed_source_entry()):
		_select_downed_source(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT))
	if _is_downed():
		_keep.sync_for(player)
	else:
		_keep.reset()
		keep_pager.reset()
	var modal := _modal_surface()
	if modal != null and not _modal_was_active:
		reset_inputs()
	_modal_was_active = modal != null
	queue_redraw()


func _fit_viewport() -> void:
	var viewport := get_viewport()
	if viewport == null:
		return
	position = Vector2.ZERO
	size = viewport.get_visible_rect().size
	_safe_insets = _display_safe_insets()
	queue_redraw()


func stick_center() -> Vector2:
	return TouchLayout.stick_center(size, _safe_insets, _bottom_safe_margin())


func turn_move_center() -> Vector2:
	return stick_center()


func turn_move_button_center(action: String) -> Vector2:
	var direction: Vector2 = TurnBasedCombat.TURN_MOVE_DIRECTIONS.get(action, Vector2.ZERO)
	if direction.is_zero_approx():
		return Vector2(-INF, -INF)
	return turn_move_center() + direction * TouchLayout.dpad_offset(self)


func turn_move_actions() -> Array[String]:
	return TURN_MOVE_ACTIONS.duplicate()


func safe_insets() -> Vector4:
	return _safe_insets


func safe_bottom_margin() -> float:
	return _bottom_safe_margin()


## Converts the platform's display-pixel safe rectangle into viewport units.
## Keeping this pure makes notches and gesture bars testable without requiring a
## particular phone or Android window in the game test runner.
static func safe_area_insets(
	viewport_size: Vector2, window_size: Vector2i, safe_area: Rect2i, window_position: Vector2i
) -> Vector4:
	return TouchSafeArea.insets(viewport_size, window_size, safe_area, window_position)


func _display_safe_insets() -> Vector4:
	if not _touch_surface_enabled:
		return Vector4.ZERO
	var window_size := DisplayServer.window_get_size()
	if window_size.x <= 0 or window_size.y <= 0:
		return Vector4.ZERO
	return safe_area_insets(
		size,
		window_size,
		DisplayServer.get_display_safe_area(),
		DisplayServer.window_get_position()
	)


func _bottom_safe_margin() -> float:
	var gesture_guard := GESTURE_GUARD_PX if _touch_surface_enabled else 0.0
	return maxf(_safe_insets.w, gesture_guard)


func button_actions() -> Array[String]:
	var actions: Array[String] = []
	for action: String in BUTTON_ACTIONS:
		actions.append(action)
	return actions


## The circles on show. Outside the phone's top-row mode all of the state's; in it the current page
## of the bottom row, synced here so every reader sees the same page (#1194).
func visible_button_actions() -> Array[String]:
	var actions := _state_button_actions()
	if not TouchTopRow.applies(size, _safe_insets):
		return actions
	var key := "downed" if _is_downed() else ("fight" if _is_turn_based_combat() else "explore")
	var pages := TouchPager.pages(actions.size(), _downed_source_actions().size())
	row_pager.sync(pages, key, _social_menu_open)
	return row_pager.shown(actions)


func _state_button_actions() -> Array[String]:
	if _is_downed():
		return DOWNED_BUTTON_ACTIONS.duplicate()
	if _is_turn_based_combat():
		var actions: Array[String] = []
		actions.assign(COMBAT_BUTTON_ACTIONS)
		if _answer_target() != null:
			actions.append(ANSWER_ACTION)
		if player != null and not Infusion.held_types(player.actor_id).is_empty():
			actions.append(TouchInfusion.ACTION)
		if TouchHold.visible_for(player, actions.size()):
			actions.append(TouchHold.ACTION)
		return actions
	return button_actions()


## The shared x-coordinate for the right-hand grid's columns. Static for `TouchKeepLayout`, so it
## takes the bottom margin the scale needs.
static func _grid_column_x(
	viewport_size: Vector2, insets: Vector4, column: int, bottom_margin := 0.0
) -> float:
	return TouchLayout.grid_column_x(viewport_size, insets, column, bottom_margin)


func button_center(action: String) -> Vector2:
	var index := visible_button_actions().find(action)
	if index < 0:
		return Vector2(-INF, -INF)
	return TouchLayout.button_center(index, size, _safe_insets, _bottom_safe_margin())


func social_button_center(action: String) -> Vector2:
	var index := SOCIAL_ACTIONS.find(action)
	if index < 0:
		return Vector2(-INF, -INF)
	return _above_grid_center(index)


## Item `index` of a row of circles laid out above the visible buttons.
func _above_grid_center(index: int) -> Vector2:
	var button_rows := ceili(float(visible_button_actions().size()) / float(BUTTON_COLUMNS))
	return TouchLayout.above_grid_center(
		index, button_rows, size, _safe_insets, _bottom_safe_margin()
	)


## A downed body's payer row (D-SACRIFICE): one flat list, recomputed from the
## ledger each time it is asked, the same way `visible_button_actions` is. Empty
## unless the body is downed. Every held skill is on it, a worn one included,
## because let go may keep any of them (RFC 0007 B3); `_downed_option_payable`
## is what keeps a worn one from reading as a payer.
func _downed_source_actions() -> Array[Dictionary]:
	if not _is_downed():
		return []
	return DownedResolver.source_entries(player.keepable_skill_ids())


## Laid out above the five downed options, row after row, with the same
## arithmetic `social_button_center` uses for its sub-menu.
func downed_source_button_center(entry: Dictionary) -> Vector2:
	var index := _downed_source_actions().find(entry)
	if index < 0:
		return Vector2(-INF, -INF)
	var at := _above_grid_center(index)  # reads the visible actions, which syncs the row pager
	var off_page := row_pager.slot(TouchPager.KIND_PAYER, index) < 0
	return Vector2(-INF, -INF) if off_page and TouchTopRow.applies(size, _safe_insets) else at


## A downed body's keep row (RFC 0011 B1b): empty unless it is shown,
## synced on read like the payer row, as many as `TouchKeepLayout` has room for.
func downed_keep_actions() -> Array[Dictionary]:
	if not _is_downed() or TouchBottomRow.list_open(self):
		return []
	_keep.sync_for(player)
	return TouchBottomRow.keep_entries(keep_pager, _keep, size, _keep_insets())


## The keep layout's insets: the safe insets with the gesture guard as the bottom margin.
func _keep_insets() -> Vector4:
	return TouchKeepLayout.with_bottom_margin(_safe_insets, _bottom_safe_margin())


func downed_keep_button_center(entry: Dictionary) -> Vector2:
	var index := downed_keep_actions().find(entry)
	if index < 0:
		return Vector2(-INF, -INF)
	return TouchKeepLayout.center(index, size, _keep_insets())


## The last meaningful thumb direction survives lifting the stick, which lets a
## later strike keep the direction a player was already facing.
func last_stick_direction() -> Vector2:
	return _last_stick_direction


## A free world touch is an aim pointer. Button and stick touches remain input
## controls, so tapping Strike does not accidentally aim at the button itself.
## If no world pointer is down, the stick's last non-zero direction is used.
func strike_aim_direction() -> Vector2:
	if _aim_pointer_index >= 0 and _aim_pointers.has(_aim_pointer_index):
		var pointer: Vector2 = _aim_pointers[_aim_pointer_index]
		var direction := pointer - _player_screen_position()
		if not direction.is_zero_approx():
			return direction.normalized()
	return _last_stick_direction


func has_active_pointer() -> bool:
	return _aim_pointer_index >= 0 and _aim_pointers.has(_aim_pointer_index)


func _player_screen_position() -> Vector2:
	if player == null or not is_instance_valid(player):
		return size * 0.5
	return player.get_global_transform_with_canvas().origin


func _modal_surface() -> Control:
	if player == null or not is_instance_valid(player) or player.screens == null:
		return null
	return player.screens.active_touch_surface()


func _input(event: InputEvent) -> void:
	if not visible:
		return
	var modal := _modal_surface()
	if modal != null:
		if event is InputEventScreenTouch:
			var touch := event as InputEventScreenTouch
			if modal is IntroSequence:
				(modal as IntroSequence).handle_touch(touch)
			elif touch.pressed:
				_handle_modal_touch(modal, touch.position)
		get_viewport().set_input_as_handled()
		return
	if event is InputEventScreenTouch:
		var touch := event as InputEventScreenTouch
		if touch.pressed:
			# A tap on the skill row (RFC 0018 H3) is the row's, not a stick, aim or button press.
			if not SkillRowEntry.tap(player, touch.position):
				_begin_touch(touch.index, touch.position)
		else:
			_end_touch(touch.index)
	elif event is InputEventScreenDrag:
		var drag := event as InputEventScreenDrag
		_drag_touch(drag.index, drag.position)
	else:
		return
	get_viewport().set_input_as_handled()


## The touch layer is above the normal CanvasLayers in the input pipeline. Route
## only the controls that already own the decision, then consume the backdrop so
## a tap cannot leak through a pause screen into movement or combat.
func _handle_modal_touch(surface: Control, at: Vector2) -> bool:
	return TouchModalTap.handle(surface, at)


func _touch_target(node: Node, at: Vector2) -> Control:
	return TouchModalTap.target(node, at)


func _begin_touch(index: int, at: Vector2, replay := false) -> void:
	if (
		_stick_index == index
		or _button_touches.has(index)
		or _turn_move_touches.has(index)
		or _aim_pointers.has(index)
	):
		_end_touch(index)
	var combat := _is_turn_based_combat()
	var turn_move := _turn_move_at(at)
	if not turn_move.is_empty():
		_press_move_button(index, turn_move)
		return
	if (
		not combat
		and _stick_index == -1
		and at.distance_to(stick_center()) <= TouchLayout.stick_radius(self) + BUTTON_HIT_MARGIN_PX
	):
		_stick_index = index
		_update_stick(at)
		return
	if not replay and TouchTopRow.applies(size, _safe_insets) and _begin_row_touch(index, at):
		return
	if _press_target(index, at):
		return
	_aim_pointers[index] = at
	_aim_pointer_index = index


## Presses the social circle, keep circle, payer circle or action button at `at`, in that order.
## False when there is none, so the touch becomes an aim pointer.
func _press_target(index: int, at: Vector2) -> bool:
	var social_action := _social_button_at(at)
	if not social_action.is_empty():
		_press_social_button(index, social_action)
		return true
	var keep_entry := TouchKeepLayout.entry_at(at, downed_keep_actions(), size, _keep_insets())
	if not keep_entry.is_empty():
		_keep.toggle(keep_entry)
		queue_redraw()
		return true
	var source_entry := _downed_source_button_at(at)
	if not source_entry.is_empty():
		_select_downed_source(source_entry)
		_set_turn_feedback("PAY WITH " + _downed_source_label(source_entry).to_upper())
		queue_redraw()
		return true
	var button := _button_at(at)
	if button.is_empty():
		return false
	_press_button(index, button)
	return true


## A press on a bottom-row target is held by its pager: a swipe pages, a tap commits on release
## as a replayed press (`_tap_row`). False when the press is none of a row's.
func _begin_row_touch(index: int, at: Vector2) -> bool:
	var social := _social_button_at(at)
	var hit := TouchBottomRow.hit_at(self, at, social, _downed_source_button_at(at), _button_at(at))
	if hit.is_empty():
		return false
	(keep_pager if hit["row"] == TouchPager.ROW_KEEP else row_pager).begin(index, at, hit)
	return true


func _drag_touch(index: int, at: Vector2) -> void:
	if row_pager.drag(index, at) or keep_pager.drag(index, at):
		return
	if index == _stick_index:
		_update_stick(at)
	elif _aim_pointers.has(index):
		_aim_pointers[index] = at
		_aim_pointer_index = index


func _end_touch(index: int) -> void:
	if index == _stick_index:
		_stick_index = -1
		_stick_vector = Vector2.ZERO
		_release_stick_actions()
	if _button_touches.has(index):
		var action: String = _button_touches[index]
		_button_touches.erase(index)
		if not _button_touches.values().has(action):
			Input.action_release(action)
	_turn_move_touches.erase(index)
	_social_touches.erase(index)
	if _aim_pointers.has(index):
		_aim_pointers.erase(index)
		_select_latest_pointer()
	_tap_row(row_pager, index)
	_tap_row(keep_pager, index)
	queue_redraw()


## Finishes a bottom-row touch: a tap is replayed as a press under a synthetic index (so this
## release does not collapse it), a pager tap pages or closes the social overlay.
func _tap_row(pager: TouchPager, index: int) -> void:
	var tap := pager.end(index)
	if tap.is_empty():
		return
	if tap["kind"] != TouchPager.KIND_PAGER:
		_begin_touch(int(tap["replay"]), tap["at"], true)
	elif pager.overlay():
		_social_menu_open = false
		_set_turn_feedback("")
	else:
		pager.go(1, true)
	queue_redraw()


## Releases each replayed tap's synthetic touch once its hold has run out.
func _physics_process(_delta: float) -> void:
	for pager: TouchPager in [row_pager, keep_pager]:
		for synthetic: int in pager.step():
			_end_touch(synthetic)


func _select_latest_pointer() -> void:
	var indexes := _aim_pointers.keys()
	if indexes.is_empty():
		_aim_pointer_index = -1
		return
	_aim_pointer_index = int(indexes[indexes.size() - 1])


func _update_stick(at: Vector2) -> void:
	var radius := TouchLayout.stick_radius(self)
	var dead_zone := STICK_DEAD_ZONE_PX * TouchLayout.scale_of(self)
	var offset := at - stick_center()
	var distance := minf(offset.length(), radius)
	if distance > 0.0:
		offset = offset.normalized() * distance
	else:
		offset = Vector2.ZERO
	_stick_vector = offset / radius
	var direction := Vector2.ZERO if distance <= 0.0 else offset.normalized()
	if distance >= dead_zone:
		_last_stick_direction = direction
	var strength := 0.0
	if distance >= dead_zone:
		strength = (distance - dead_zone) / (radius - dead_zone)
	var input_vector := direction * clampf(strength, 0.0, 1.0)
	_set_axis_action("move_left", -input_vector.x)
	_set_axis_action("move_right", input_vector.x)
	_set_axis_action("move_up", -input_vector.y)
	_set_axis_action("move_down", input_vector.y)
	var sprint_strength := distance / radius
	if sprint_strength >= STICK_SPRINT_THRESHOLD:
		Input.action_press("sprint", sprint_strength)
	else:
		Input.action_release("sprint")
	queue_redraw()


func _set_axis_action(action: String, strength: float) -> void:
	if strength <= 0.0:
		Input.action_release(action)
		return
	Input.action_press(action, clampf(strength, 0.0, 1.0))


func _release_stick_actions() -> void:
	for action: String in STICK_ACTIONS:
		Input.action_release(action)


func _button_at(at: Vector2) -> String:
	var reach := TouchLayout.button_radius(self) + BUTTON_HIT_MARGIN_PX
	for action: String in visible_button_actions():
		if at.distance_to(button_center(action)) <= reach:
			return action
	return ""


func _turn_move_at(at: Vector2) -> String:
	var reach := TouchLayout.dpad_button_radius(self) + BUTTON_HIT_MARGIN_PX
	for action: String in TURN_MOVE_ACTIONS:
		if at.distance_to(turn_move_button_center(action)) <= reach:
			return action
	return ""


func _press_move_button(index: int, action: String) -> void:
	_turn_move_touches[index] = action
	var direction: Vector2 = TurnBasedCombat.TURN_MOVE_DIRECTIONS.get(action, Vector2.ZERO)
	if not direction.is_zero_approx():
		_last_stick_direction = direction
	_press_turn_move(action)
	queue_redraw()


func _social_button_at(at: Vector2) -> String:
	if not _social_menu_open:
		return ""
	var reach := TouchLayout.button_radius(self) + BUTTON_HIT_MARGIN_PX
	for action: String in SOCIAL_ACTIONS:
		if at.distance_to(social_button_center(action)) <= reach:
			return action
	return ""


func _downed_source_button_at(at: Vector2) -> Dictionary:
	var reach := TouchLayout.button_radius(self) + BUTTON_HIT_MARGIN_PX
	for entry: Dictionary in _downed_source_actions():
		if at.distance_to(downed_source_button_center(entry)) <= reach:
			return entry
	return {}


func _select_downed_source(entry: Dictionary) -> void:
	_downed_source = DownedResolver.source_of_entry(entry)
	_downed_skill_id = DownedResolver.skill_id_of_entry(entry)


func _downed_source_entry() -> Dictionary:
	return DownedResolver.entry_for(_downed_source, _downed_skill_id)


func _downed_source_label(entry: Dictionary) -> String:
	var source := DownedResolver.source_of_entry(entry)
	if DOWNED_SOURCE_LABELS.has(source):
		return String(DOWNED_SOURCE_LABELS[source])
	var skill_id := DownedResolver.skill_id_of_entry(entry)
	var skill_name := DownedKeepRow.name_for(SkillLedger.skills_for(player.actor_id), skill_id)
	return skill_name.left(DOWNED_SOURCE_LABEL_CHARS)


func _press_button(index: int, action: String) -> void:
	if DOWNED_BUTTON_ACTIONS.has(action):
		_submit_downed_action(action)
		return
	if action == ANSWER_ACTION or action == TouchInfusion.ACTION or action == TouchHold.ACTION:
		_press_answer_or_side(action)
		return
	if action == "social_menu" and _is_turn_based_combat():
		_social_menu_open = not _social_menu_open
		_set_turn_feedback("SOCIAL ACTIONS" if _social_menu_open else "")
		queue_redraw()
		return
	if _is_turn_based_combat() and TurnBasedCombat.TURN_ACTIONS.has(action):
		_submit_turn_action(action)
		return
	if action in LOCAL_MENU_ACTIONS:
		TouchArmedEntry.toggle_local(player, action)
		return
	if action in TOGGLE_ACTIONS:
		var on: bool = _toggle_states[action]
		_toggle_states[action] = not on
		if on:
			Input.action_release(action)
		else:
			Input.action_press(action)
		queue_redraw()
		return
	var already_held := _button_touches.values().has(action)
	_button_touches[index] = action
	if not already_held:
		Input.action_press(action)
	queue_redraw()


## The answer button stands up the called-out ally; the infuse circle cycles the armed type
## and the hold circle toggles the hold flag, both under the same turn guard as a turn
## action (so a press that cannot act changes nothing).
func _press_answer_or_side(action: String) -> void:
	if action == ANSWER_ACTION:
		_submit_answer_call_out()
		return
	if action == TouchHold.ACTION:
		_set_turn_feedback(TouchHold.press(_infusion, player, _can_choose_turn_action()))
	elif _can_choose_turn_action():
		_set_turn_feedback(TouchInfusion.cycle(_infusion, player))
	queue_redraw()


func _press_social_button(index: int, action: String) -> void:
	_social_touches[index] = action
	if _can_choose_turn_action() and player != null:
		_set_turn_feedback(action.to_upper())
		InfusionRequest.press_armed(player, action, _infusion)
		_social_menu_open = false
	queue_redraw()


## A phone can deliver a press and release between two physics ticks. Calling
## `Input.action_press()` for a turn action in that window loses the edge before
## `PlayerActor._poll_verbs()` can see it. Turn buttons therefore submit to the
## same request method as the desktop action bar. Outside a fight the other
## buttons keep `_press_button`'s held InputMap path.
func _submit_turn_action(action: String) -> void:
	if not _can_choose_turn_action() or player == null:
		return
	if action == "dodge":
		player.last_dodge_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
	_social_menu_open = false
	_set_turn_feedback(String(BUTTON_LABELS.get(action, action)).to_upper())
	InfusionRequest.press_armed(player, action, _infusion)
	queue_redraw()


## A downed option is a direct request for the same edge-loss reason as
## `_submit_turn_action`, to the same method the downed panel calls, with the
## payer picked on the payer row. Let go keeps what the keep row names, or the
## payer row's skill while that row is hidden, and sends nothing the authority
## would refuse.
func _submit_downed_action(action: String) -> void:
	if player == null:
		return
	_keep.sync_for(player)
	if action == DownedResolver.LET_GO and not _keep.can_let_go():
		return
	_set_turn_feedback(String(BUTTON_LABELS.get(action, action)).to_upper())
	player.request_downed_action(
		action,
		_downed_source,
		_downed_skill_id,
		_keep.list_for(action, _downed_skill_id),
		_keep.bought_for(action)
	)
	queue_redraw()


## Answers the open call-out the action panel's Answer button would, through the
## same `PlayerActor` request (D-INPUT), for the same edge-loss reason as
## `_submit_turn_action`.
func _submit_answer_call_out() -> void:
	if not _can_choose_turn_action() or player == null:
		return
	var target := _answer_target()
	if target == null:
		return
	_social_menu_open = false
	_set_turn_feedback(String(BUTTON_LABELS[ANSWER_ACTION]).to_upper())
	player.request_answer_call_out(target)
	queue_redraw()


func _answer_target() -> PlayerActor:
	if player == null or not is_instance_valid(player):
		return null
	var arena := Arena.containing(player)
	return null if arena == null else arena.turn_controller.call_out_awaiting_answer(player)


func _press_turn_move(action: String) -> void:
	if not _can_choose_turn_action() or player == null:
		return
	var direction: Vector2 = TurnBasedCombat.TURN_MOVE_DIRECTIONS.get(action, Vector2.ZERO)
	if direction.is_zero_approx():
		return
	var arena := Arena.containing(player)
	if arena == null or not arena.turn_controller.request_player_move_step(player, direction):
		return
	_last_stick_direction = direction
	_set_turn_feedback("MOVE " + String(TURN_MOVE_LABELS[action]))
	queue_redraw()


func _set_turn_feedback(text: String) -> void:
	_turn_feedback = text
	# wall-clock: presentation
	_turn_feedback_until_ms = Time.get_ticks_msec() + 1400 if not text.is_empty() else 0


func _is_turn_based_combat() -> bool:
	if player == null or not is_instance_valid(player):
		return false
	var arena := Arena.containing(player)
	return arena != null and arena.turn_controller.is_combat_for(player)


func _is_downed() -> bool:
	return player != null and is_instance_valid(player) and player.is_downed


## Display only, like the battle panel's disabled buttons: the authority is what
## refuses an unpayable option. Asked of the payer picked on the payer row. Let
## go is paid by nothing; it is available whenever its keep would be accepted.
func _downed_option_payable(action: String) -> bool:
	if action == DownedResolver.LET_GO:
		_keep.sync_for(player)
		return _keep.can_let_go()
	return DownedResolver.can_afford_source(
		action,
		_downed_source,
		player.hp_max,
		player.downed_panel_params,
		player.can_sacrifice_skill(_downed_skill_id),
		player.can_sacrifice_scar(),
		GameOverFlow.living_downer(player) != null
	)


func _can_choose_turn_action() -> bool:
	if player == null:
		return false
	var arena := Arena.containing(player)
	return (
		arena != null
		and arena.turn_controller.enabled
		and arena.turn_controller.is_player_turn(player)
	)


func reset_inputs() -> void:
	_release_stick_actions()
	for action: String in BUTTON_ACTIONS:
		Input.action_release(action)
	for action: String in TOGGLE_ACTIONS:
		_toggle_states[action] = false
	_stick_index = -1
	_stick_vector = Vector2.ZERO
	_last_stick_direction = Vector2.ZERO
	_button_touches.clear()
	_turn_move_touches.clear()
	_social_touches.clear()
	_social_menu_open = false
	_select_downed_source(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT))
	_keep.reset()
	row_pager.reset()
	keep_pager.reset()
	_turn_feedback = ""
	_turn_feedback_until_ms = 0
	_infusion.clear()
	_aim_pointers.clear()
	_aim_pointer_index = -1
	queue_redraw()


func _exit_tree() -> void:
	reset_inputs()


func _draw() -> void:
	if _modal_surface() != null:
		return
	var font := ThemeDB.fallback_font
	var combat := _is_turn_based_combat()
	_draw_turn_move_pad(font)
	if combat:
		_draw_turn_status(font)

	var buttons_enabled := not combat or _can_choose_turn_action()
	var downed := _is_downed()
	var armed := TouchInfusion.armed(_infusion, player)
	var radius := TouchLayout.button_radius(self)
	var cluster := TouchLayout.scale_of(self)
	for action: String in visible_button_actions():
		var button := button_center(action)
		var color := BUTTON_ACTIVE_COLOR if _button_is_active(action) else BUTTON_COLOR
		if not buttons_enabled or (downed and not _downed_option_payable(action)):
			color.a = 0.38
		draw_circle(button, radius, color)
		draw_arc(button, radius, 0.0, TAU, 32, BUTTON_RING_COLOR, 2.0)
		TouchVerbMarks.draw_button(
			self, font, button, action, String(BUTTON_LABELS[action]), armed, _draw_label, cluster
		)
		TouchVerbCost.draw(self, font, button, player, action, combat, armed)
	if _social_menu_open:
		for action: String in SOCIAL_ACTIONS:
			var button := social_button_center(action)
			var color := (
				BUTTON_ACTIVE_COLOR if _social_touches.values().has(action) else BUTTON_COLOR
			)
			if not buttons_enabled:
				color.a = 0.38
			draw_circle(button, radius, color)
			draw_arc(button, radius, 0.0, TAU, 32, BUTTON_RING_COLOR, 2.0)
			TouchVerbMarks.draw_button(
				self, font, button, action, action.capitalize(), armed, _draw_label, cluster
			)
			TouchVerbCost.draw(self, font, button, player, action, combat, armed)
	var chosen := _downed_source_entry()
	for entry: Dictionary in _downed_source_actions():
		var button := downed_source_button_center(entry)
		if not button.is_finite():
			continue
		draw_circle(button, radius, BUTTON_ACTIVE_COLOR if entry == chosen else BUTTON_COLOR)
		draw_arc(button, radius, 0.0, TAU, 32, BUTTON_RING_COLOR, 2.0)
		_draw_label(font, button, _downed_source_label(entry))
	if not TouchBottomRow.list_open(self):
		TouchKeepLayout.draw(self, font, downed_keep_actions(), _keep, _keep_insets(), _draw_label)
		TouchDownedResult.draw(self, font, player, _keep_insets(), _keep)
	TouchBottomRow.draw_pagers(self, font, _draw_label)


func _draw_turn_move_pad(font: Font) -> void:
	var center := turn_move_center()
	var radius := TouchLayout.dpad_button_radius(self)
	var move_buttons_enabled := not _is_turn_based_combat() or _can_choose_turn_action()
	draw_circle(center, TouchLayout.pad_radius(self), UITokens.TOUCH_PAD)
	draw_arc(center, TouchLayout.pad_radius(self), 0.0, TAU, 48, STICK_RING_COLOR, 2.0)
	draw_circle(center, 24.0 * TouchLayout.scale_of(self), STICK_BASE_COLOR)
	for action: String in TURN_MOVE_ACTIONS:
		var button := turn_move_button_center(action)
		var color := (
			BUTTON_ACTIVE_COLOR if _turn_move_touches.values().has(action) else BUTTON_COLOR
		)
		if not move_buttons_enabled:
			color.a = 0.38
		draw_circle(button, radius, color)
		draw_arc(button, radius, 0.0, TAU, 32, BUTTON_RING_COLOR, 2.0)
		_draw_label(font, button, String(TURN_MOVE_LABELS[action]))


## The touch status line's words, from `TurnStatus`.
func turn_status_text() -> String:
	var fresh := Time.get_ticks_msec() < _turn_feedback_until_ms  # wall-clock: presentation
	var feedback := _turn_feedback if fresh else ""
	var font := ThemeDB.fallback_font
	var measure := func(line: String) -> float:
		return font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE).x
	var avail := TouchLayout.status_avail(self, _social_menu_open)
	var can_choose := _can_choose_turn_action()
	return TurnStatus.touch_text(player, can_choose, feedback, _infusion, avail, measure)


func _draw_turn_status(font: Font) -> void:
	var status := turn_status_text()
	var text_size := font.get_string_size(status, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE)
	var rect := TouchLayout.status_rect(self, text_size.x, _social_menu_open)
	var measure := func(line: String) -> float:
		return font.get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE).x
	status = TouchLayout.status_text(status, rect.size.x - TouchLayout.STATUS_PAD_PX * 2.0, measure)
	draw_rect(rect, UITokens.GROUND_OVERLAY, true)
	draw_rect(rect, BUTTON_RING_COLOR, false, 2.0)
	_draw_label(font, rect.position + rect.size * 0.5, status)


func _button_is_active(action: String) -> bool:
	if action == "social_menu" and _social_menu_open:
		return true
	if action in TOGGLE_ACTIONS:
		return bool(_toggle_states[action])
	return _button_touches.values().has(action) or TouchHold.lit(action, _infusion)


func _draw_label(font: Font, center: Vector2, label: String) -> void:
	var text_size := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE)
	var at := center - Vector2(text_size.x * 0.5, -font.get_ascent(LABEL_FONT_SIZE) * 0.5)
	draw_string(
		font,
		at + Vector2(2.0, 2.0),
		label,
		HORIZONTAL_ALIGNMENT_LEFT,
		-1.0,
		LABEL_FONT_SIZE,
		BUTTON_TEXT_SHADOW_COLOR
	)
	draw_string(
		font, at, label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE, BUTTON_TEXT_COLOR
	)
