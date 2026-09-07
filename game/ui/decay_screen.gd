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
## How much one press of a row's +/- moves that skill's share.
const ALLOCATION_STEP := 1.0
const PANEL_WIDTH_PX := 420.0
const PANEL_MARGIN_PX := 40.0
const ROW_HEIGHT_PX := 28.0
const BACKDROP_COLOR := Color(0.05, 0.05, 0.07, 0.92)

var _debt: Dictionary = {}
var _allocations: Dictionary = {}
var _reset_armed := false
var _rows: VBoxContainer = null
var _title: Label = null
var _summary: Label = null
var _reset_button: Button = null
var _accept_button: Button = null


func _ready() -> void:
	visible = false
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_STOP

	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = BACKDROP_COLOR
	backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(backdrop)

	var panel := VBoxContainer.new()
	panel.name = "Panel"
	panel.position = Vector2(PANEL_MARGIN_PX, PANEL_MARGIN_PX)
	panel.size = Vector2(PANEL_WIDTH_PX, ROW_HEIGHT_PX)
	add_child(panel)

	_title = Label.new()
	_title.name = "Title"
	panel.add_child(_title)

	_rows = VBoxContainer.new()
	_rows.name = "Rows"
	panel.add_child(_rows)

	_summary = Label.new()
	_summary.name = "Summary"
	panel.add_child(_summary)

	_reset_button = Button.new()
	_reset_button.name = "ResetButton"
	_reset_button.pressed.connect(request_reset)
	panel.add_child(_reset_button)

	_accept_button = Button.new()
	_accept_button.name = "AcceptButton"
	_accept_button.pressed.connect(accept)
	panel.add_child(_accept_button)


## Opens on a `decay_debt` document. Every previous answer is dropped: a debt is
## a fresh question, and carrying yesterday's allocation into it would spend
## proficiency the player never looked at.
func open_with_debt(debt: Dictionary) -> void:
	_debt = debt
	_allocations = {}
	_reset_armed = false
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
	var capped := clampf(amount, 0.0, _proficiency_of(skill_id))
	if capped <= 0.0:
		_allocations.erase(skill_id)
	else:
		_allocations[skill_id] = capped
	_refresh()


## Arm, then Accept. Zeroing a whole tree on one press is the kind of thing a
## player does by accident exactly once.
func request_reset() -> void:
	_reset_armed = not _reset_armed
	_refresh()


func is_reset_armed() -> bool:
	return _reset_armed


## An actor with no skills still owes a debt, and `apply_decay` refuses an empty
## distribution against a nonzero one — so a reset is the only answer the oracle
## will take, and the screen stops pretending there is a choice.
func forces_reset() -> bool:
	return _skills().is_empty() and pending_decay() > 0.0


func can_accept() -> bool:
	if _debt.is_empty():
		return false
	if _reset_armed or forces_reset():
		return true
	return absf(allocated_total() - pending_decay()) <= SUM_TOLERANCE


## The committed answer as a `decay_distribution`, or an empty dictionary when
## there is nothing legal to commit. Validated before it leaves: a document the
## contract rejects is one the oracle would refuse anyway, and finding that out
## here names the field rather than reporting a status code.
func accept() -> Dictionary:
	if not can_accept():
		return {}
	var doc := _build_distribution()
	var errors := ContractLoader.validate("decay_distribution", doc)
	if not errors.is_empty():
		push_warning("decay: the screen built an illegal distribution: %s" % errors[0])
		return {}
	visible = false
	distribution_ready.emit(doc)
	return doc


func _build_distribution() -> Dictionary:
	var actor := String(_debt.get("actor", ""))
	if _reset_armed or forces_reset():
		return {"actor": actor, "reset": true}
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


func _rebuild_rows() -> void:
	if _rows == null:
		return
	for child in _rows.get_children():
		_rows.remove_child(child)
		child.queue_free()
	for skill: Dictionary in _skills():
		_rows.add_child(_build_row(skill))


## One skill as a row: what it is called, how much of it is left, and the two
## presses that move its share. A bar rather than a number for the proficiency,
## so what the debt is eating reads at a glance.
func _build_row(skill: Dictionary) -> HBoxContainer:
	var skill_id := String(skill["skill_id"])
	var row := HBoxContainer.new()
	# Node names cannot carry `:` and every skill id does, so the id travels as
	# metadata rather than being reconstructed from a mangled name — a skill id
	# has hyphens of its own, and un-mangling one would corrupt it.
	row.name = "Row%d" % _rows.get_child_count()
	row.set_meta("skill_id", skill_id)
	row.custom_minimum_size = Vector2(PANEL_WIDTH_PX, ROW_HEIGHT_PX)

	var name_label := Label.new()
	name_label.name = "Name"
	name_label.text = String(skill["name"])
	row.add_child(name_label)

	var bar := ProgressBar.new()
	bar.name = "Proficiency"
	bar.max_value = 100.0
	bar.value = float(skill["proficiency"])
	bar.show_percentage = false
	row.add_child(bar)

	var share := Label.new()
	share.name = "Share"
	row.add_child(share)

	var less := Button.new()
	less.name = "Less"
	less.text = "-"
	less.pressed.connect(_step_allocation.bind(skill_id, -ALLOCATION_STEP))
	row.add_child(less)

	var more := Button.new()
	more.name = "More"
	more.text = "+"
	more.pressed.connect(_step_allocation.bind(skill_id, ALLOCATION_STEP))
	row.add_child(more)
	return row


func _step_allocation(skill_id: String, delta: float) -> void:
	set_allocation(skill_id, float(_allocations.get(skill_id, 0.0)) + delta)


func _refresh() -> void:
	if _title == null:
		return
	_title.text = "You died on floor %d." % int(_debt.get("floor", 0))
	_summary.text = (
		"reset every skill"
		if forces_reset()
		else "%.1f of %.1f assigned" % [allocated_total(), pending_decay()]
	)
	_reset_button.text = "confirm: reset every skill" if _reset_armed else "reset every skill"
	_reset_button.disabled = forces_reset()
	_accept_button.text = "accept"
	_accept_button.disabled = not can_accept()
	for row in _rows.get_children():
		var share := row.get_node_or_null("Share") as Label
		if share == null:
			continue
		share.text = "-%.1f" % float(_allocations.get(String(row.get_meta("skill_id", "")), 0.0))
