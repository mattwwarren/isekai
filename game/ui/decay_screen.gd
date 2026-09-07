class_name DecayScreen
extends Control

## Where a death's cost lands (D-DEATH). The oracle states the debt and lists
## what the actor holds; this is the only thing that decides which skills fade.
##
## Attached at runtime under the local player alone, the same way `WarpMenu` and
## the camera are and for the same reason: a screen riding every replicated copy
## would show the whole table one player's tree. It opens on a replicated
## sequence number rather than a keypress, which is what makes it the authority's
## decision to present, and blocks that player's own input while it is up.

## The answer, once the player has committed to it. `PlayerActor` carries it to
## the authority; nothing here talks to the oracle.
signal distribution_ready(distribution: Dictionary)

## Float slack on "the shares add up". The two sides compute the same sum from
## the same numbers, so anything wider would wave a real disagreement through --
## the same reasoning behind the oracle's own DISTRIBUTION_TOLERANCE.
const SUM_TOLERANCE := 0.001
## How much one press of a row's +/- moves that skill's share, and how much a
## press with shift held moves it instead.
const ALLOCATION_STEP := 1.0
const SHIFT_ALLOCATION_STEP := 5.0
const PANEL_WIDTH_PX := 480.0
const ROW_HEIGHT_PX := 28.0
const BAR_WIDTH_PX := 160.0
## Dims the world behind the panel to 40% visible rather than blacking it out --
## a debt screen is a decision, not a loading curtain.
const BACKDROP_COLOR := Color(0.05, 0.05, 0.07, 0.6)
## A reset arm and its confirming second press have to land close enough
## together to read as one gesture; long enough to actually see the countdown
## and press again, short enough that walking away doesn't leave it live.
const RESET_CONFIRM_WINDOW_MS := 2000
## Holding a +/- button fires once immediately, then waits this long before the
## first repeat -- long enough that a single deliberate press never doubles up.
const HOLD_REPEAT_INITIAL_DELAY_MS := 400
## Every repeat after the first comes this often.
const HOLD_REPEAT_INTERVAL_MS := 120
const PROFICIENCY_LOSS_COLOR := Color("5c1a1a")
const SELECTED_ROW_COLOR := Color("f1c40f")
const ACCEPT_ENABLED_COLOR := Color("27ae60")
const ACCEPT_DISABLED_COLOR := Color(0.3, 0.3, 0.32, 1.0)

## Wall-clock deadline for a pending reset arm, the same backdatable-deadline
## convention `HitStop.until_ms` uses -- public so a suite can back-date it
## rather than wait out a real 2s.
var reset_armed_until_ms := 0
## Wall-clock deadline for the next hold-to-repeat step. Public for the same
## reason.
var repeat_next_ms := 0

var _debt: Dictionary = {}
var _allocations: Dictionary = {}
var _reset_armed := false
var _held_skill_id := ""
var _held_sign := 0.0
var _selected_index := 0
var _rows: VBoxContainer = null
var _panel: VBoxContainer = null
var _title: Label = null
var _sum_bar: ProgressBar = null
var _summary: Label = null
var _reset_button: Button = null
var _accept_button: Button = null


func _ready() -> void:
	visible = false
	# `set_anchors_preset` alone only sets the anchor ratios; since this node is
	# already inside the tree by the time `_ready()` runs, the offsets need to be
	# resolved against the current parent size right away, not left for the next
	# layout pass, or `self` (and the full-rect `Backdrop` child anchored to it)
	# stays sized (0, 0).
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = BACKDROP_COLOR
	backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(backdrop)

	_panel = VBoxContainer.new()
	_panel.name = "Panel"
	_panel.size = Vector2(PANEL_WIDTH_PX, ROW_HEIGHT_PX)
	_panel.resized.connect(_center_panel)
	add_child(_panel)

	_title = Label.new()
	_title.name = "Title"
	_panel.add_child(_title)

	_rows = VBoxContainer.new()
	_rows.name = "Rows"
	_panel.add_child(_rows)

	_sum_bar = ProgressBar.new()
	_sum_bar.name = "SumBar"
	_sum_bar.show_percentage = false
	_panel.add_child(_sum_bar)

	_summary = Label.new()
	_summary.name = "Summary"
	_panel.add_child(_summary)

	_reset_button = Button.new()
	_reset_button.name = "ResetButton"
	_reset_button.pressed.connect(request_reset)
	_panel.add_child(_reset_button)

	_accept_button = Button.new()
	_accept_button.name = "AcceptButton"
	_accept_button.pressed.connect(accept)
	_accept_button.add_theme_stylebox_override("normal", _flat_box(ACCEPT_ENABLED_COLOR))
	_accept_button.add_theme_stylebox_override("disabled", _flat_box(ACCEPT_DISABLED_COLOR))
	_panel.add_child(_accept_button)

	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_center_panel)
	_center_panel()


func _process(_delta: float) -> void:
	if not visible:
		return
	var now := Time.get_ticks_msec()
	if _reset_armed and now >= reset_armed_until_ms:
		_reset_armed = false
		_refresh()
	if _held_skill_id != "" and now >= repeat_next_ms:
		_step_allocation(_held_skill_id, _held_sign * _current_step())
		repeat_next_ms = now + HOLD_REPEAT_INTERVAL_MS
	if Input.is_action_just_pressed("ui_down"):
		_move_selection(1)
	elif Input.is_action_just_pressed("ui_up"):
		_move_selection(-1)
	elif Input.is_action_just_pressed("ui_left"):
		_adjust_selected(-_current_step())
	elif Input.is_action_just_pressed("ui_right"):
		_adjust_selected(_current_step())
	elif Input.is_action_just_pressed("ui_accept"):
		accept()


## Opens on a `decay_debt` document. Every previous answer is dropped: a debt is
## a fresh question, and carrying yesterday's allocation into it would spend
## proficiency the player never looked at.
func open_with_debt(debt: Dictionary) -> void:
	_debt = debt
	_allocations = {}
	_reset_armed = false
	reset_armed_until_ms = 0
	_held_skill_id = ""
	_selected_index = 0
	_rebuild_rows()
	_refresh()
	visible = true


## What the debt costs, and what the player has assigned so far. Both public so a
## suite can assert the arithmetic without reading a Label back.
func pending_decay() -> float:
	return float(_debt.get("pending_decay", 0.0))


func allocated_total() -> float:
	var total := 0.0
	for skill_id: String in _allocations:
		total += float(_allocations[skill_id])
	return total


## Assigns one skill's share, clamped to what that skill can actually absorb: the
## oracle refuses a share larger than the proficiency behind it, so offering one
## here would only produce a rejection the player cannot act on.
func set_allocation(skill_id: String, amount: float) -> void:
	_reset_armed = false
	var capped := clampf(amount, 0.0, _proficiency_of(skill_id))
	if capped <= 0.0:
		_allocations.erase(skill_id)
	else:
		_allocations[skill_id] = capped
	_refresh()


## Arm, then confirm with a second press inside the window -- zeroing a whole
## tree on one press is the kind of thing a player does by accident exactly
## once. The confirming press commits directly (R1): accept() never submits a
## reset, so this is the only path a reset ever leaves this screen by.
func request_reset() -> void:
	var now := Time.get_ticks_msec()
	if _reset_armed and now < reset_armed_until_ms:
		_reset_armed = false
		reset_armed_until_ms = 0
		var actor := String(_debt.get("actor", ""))
		_commit({"actor": actor, "reset": true})
		return
	_reset_armed = true
	reset_armed_until_ms = now + RESET_CONFIRM_WINDOW_MS
	_refresh()


func is_reset_armed() -> bool:
	return _reset_armed


func can_accept() -> bool:
	if _debt.is_empty() or _reset_armed:
		return false
	return absf(allocated_total() - pending_decay()) <= SUM_TOLERANCE


## The committed answer as a `decay_distribution`, or an empty dictionary when
## there is nothing legal to commit.
func accept() -> Dictionary:
	if not can_accept():
		return {}
	return _commit(_build_distribution())


func selected_index() -> int:
	return _selected_index


## Never signed, and never "0.0" for a value that is actually zero -- the
## share a player has not touched yet reads as a plain "0", not the ticket's
## own bug of a bare minus sign.
static func format_loss(amount: float) -> String:
	if is_zero_approx(amount):
		return "0"
	if is_equal_approx(amount, roundf(amount)):
		return str(int(roundf(amount)))
	return "%.1f" % amount


## The single send path, for both a partial distribution and a reset: validates
## against the contract before it leaves, hides the screen, and emits the
## answer -- a document the contract rejects is one the oracle would refuse
## anyway, and finding that out here names the field rather than reporting a
## status code.
func _commit(doc: Dictionary) -> Dictionary:
	var errors := ContractLoader.validate("decay_distribution", doc)
	if not errors.is_empty():
		push_warning("decay: the screen built an illegal distribution: %s" % errors[0])
		return {}
	visible = false
	distribution_ready.emit(doc)
	return doc


func _build_distribution() -> Dictionary:
	var actor := String(_debt.get("actor", ""))
	var shares: Dictionary = {}
	for skill_id: String in _allocations:
		shares[skill_id] = float(_allocations[skill_id])
	return {"actor": actor, "distribution": shares, "reset": false}


func _skills() -> Array:
	var skills: Variant = _debt.get("skills", [])
	if typeof(skills) != TYPE_ARRAY:
		return []
	return skills


func _proficiency_of(skill_id: String) -> float:
	for skill: Dictionary in _skills():
		if String(skill["skill_id"]) == skill_id:
			return float(skill["proficiency"])
	return 0.0


func _selected_skill_id() -> String:
	var skills := _skills()
	if _selected_index < 0 or _selected_index >= skills.size():
		return ""
	return String((skills[_selected_index] as Dictionary)["skill_id"])


func _move_selection(direction: int) -> void:
	var count := _skills().size()
	if count == 0:
		return
	_selected_index = clampi(_selected_index + direction, 0, count - 1)
	_refresh()


func _adjust_selected(delta: float) -> void:
	var skill_id := _selected_skill_id()
	if skill_id == "":
		return
	_step_allocation(skill_id, delta)


## Shift steps by 5 instead of 1, read live off the physical key each time a
## step is about to apply -- so toggling shift mid-hold changes the very next
## repeat rather than only whichever state was true when the hold began.
func _current_step() -> float:
	return SHIFT_ALLOCATION_STEP if Input.is_key_pressed(KEY_SHIFT) else ALLOCATION_STEP


func _rebuild_rows() -> void:
	if _rows == null:
		return
	for child in _rows.get_children():
		_rows.remove_child(child)
		child.queue_free()
	for skill: Dictionary in _skills():
		_rows.add_child(_build_row(skill))


## One skill as a row: what it is called, how much of it is left, and the two
## presses that move its share. The proficiency bar is a stacked pair, the same
## shape `Actor` draws its HP in: `Proficiency` sits behind and owns the track,
## `ProficiencyLoss` sits in front holding `proficiency - loss` in a darker
## fill, so the strip the smaller front bar leaves exposed is what the debt is
## about to take.
func _build_row(skill: Dictionary) -> HBoxContainer:
	var skill_id := String(skill["skill_id"])
	var row := HBoxContainer.new()
	# Node names cannot carry `:` and every skill id does, so the id travels as
	# metadata rather than being reconstructed from a mangled name -- a skill id
	# has hyphens of its own, and un-mangling one would corrupt it.
	row.name = "Row%d" % _rows.get_child_count()
	row.set_meta("skill_id", skill_id)
	row.custom_minimum_size = Vector2(PANEL_WIDTH_PX, ROW_HEIGHT_PX)

	var name_label := Label.new()
	name_label.name = "Name"
	name_label.text = String(skill["name"])
	row.add_child(name_label)

	var bar_stack := Control.new()
	bar_stack.name = "BarStack"
	bar_stack.custom_minimum_size = Vector2(BAR_WIDTH_PX, ROW_HEIGHT_PX)
	row.add_child(bar_stack)

	var proficiency := float(skill["proficiency"])

	# Loss reads right-to-left: `back` carries the full proficiency in the dark
	# loss color and sits behind; `front` sits on top holding only the kept
	# amount, in the default fill color, with a transparent background so
	# back's dark strip shows through past front's value -- the same
	# ghost-behind/current-on-top relationship as actor.gd's HpBar pair.
	var back := ProgressBar.new()
	back.name = "Proficiency"
	back.max_value = 100.0
	back.value = proficiency
	back.show_percentage = false
	back.set_anchors_preset(Control.PRESET_FULL_RECT)
	back.add_theme_stylebox_override("fill", _flat_box(PROFICIENCY_LOSS_COLOR))
	bar_stack.add_child(back)

	var front := ProgressBar.new()
	front.name = "ProficiencyLoss"
	front.max_value = 100.0
	front.value = proficiency
	front.show_percentage = false
	front.set_anchors_preset(Control.PRESET_FULL_RECT)
	front.add_theme_stylebox_override("background", _flat_box(Color.TRANSPARENT))
	bar_stack.add_child(front)

	var share := Label.new()
	share.name = "Share"
	row.add_child(share)

	var less := Button.new()
	less.name = "Less"
	less.text = "-"
	less.button_down.connect(_begin_hold.bind(skill_id, -1.0))
	less.button_up.connect(_end_hold)
	row.add_child(less)

	var more := Button.new()
	more.name = "More"
	more.text = "+"
	more.button_down.connect(_begin_hold.bind(skill_id, 1.0))
	more.button_up.connect(_end_hold)
	row.add_child(more)
	return row


func _step_allocation(skill_id: String, delta: float) -> void:
	set_allocation(skill_id, float(_allocations.get(skill_id, 0.0)) + delta)


func _begin_hold(skill_id: String, sign: float) -> void:
	_held_skill_id = skill_id
	_held_sign = sign
	_step_allocation(skill_id, sign * _current_step())
	repeat_next_ms = Time.get_ticks_msec() + HOLD_REPEAT_INITIAL_DELAY_MS


func _end_hold() -> void:
	_held_skill_id = ""


func _center_panel() -> void:
	if _panel == null or not is_inside_tree():
		return
	var viewport_size := get_viewport_rect().size
	_panel.position = ((viewport_size - _panel.size) / 2.0).round()


func _flat_box(color: Color) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	return box


func _refresh() -> void:
	if _title == null:
		return
	var floor_index := int(_debt.get("floor", 0))
	_title.text = (
		"You died on floor %d. Choose what to lose. (%s)"
		% [floor_index, format_loss(pending_decay())]
	)

	_summary.text = (
		"%s of %s assigned" % [format_loss(allocated_total()), format_loss(pending_decay())]
	)
	if not can_accept() and not _reset_armed:
		var remaining := pending_decay() - allocated_total()
		_summary.text += " -- assign %s more" % format_loss(remaining)

	if _reset_armed:
		var ms_left := maxi(reset_armed_until_ms - Time.get_ticks_msec(), 0)
		var seconds_left := int(ceilf(float(ms_left) / 1000.0))
		_reset_button.text = "confirm: reset every skill (%ds)" % seconds_left
	else:
		_reset_button.text = "reset every skill"
	_reset_button.disabled = false

	_accept_button.text = "accept"
	_accept_button.disabled = not can_accept()

	_sum_bar.max_value = maxf(pending_decay(), SUM_TOLERANCE)
	_sum_bar.value = allocated_total()

	for i in range(_rows.get_child_count()):
		var row := _rows.get_child(i)
		var skill_id := String(row.get_meta("skill_id", ""))
		var loss := float(_allocations.get(skill_id, 0.0))
		var proficiency := _proficiency_of(skill_id)

		var front := row.get_node_or_null("BarStack/ProficiencyLoss") as ProgressBar
		if front != null:
			front.value = proficiency - loss

		var share := row.get_node_or_null("Share") as Label
		if share != null:
			share.text = format_loss(loss)

		var name_label := row.get_node_or_null("Name") as Label
		if name_label != null:
			if i == _selected_index:
				name_label.add_theme_color_override("font_color", SELECTED_ROW_COLOR)
			else:
				name_label.remove_theme_color_override("font_color")
