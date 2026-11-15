class_name VerbCostChip
extends RefCounted

## What a verb costs, drawn on its battle-bar button (RFC 0018 H4, #1086): a small chip at the
## button's right edge, in the body hue, holding the body cost ("15", or "6/s" for a stance held
## per second). An infused row adds a mana chip under it in the mana hue. A verb on cooldown adds
## "N turns" under the body chip, in tokens that are not a pool, since a cooldown is no pool's.
##
## A Button cannot take a drawn badge, so the chips are one child control and the button's right
## content margin is widened to leave them room: the same technique `VerbMarkButton` uses on the
## left. The button's text is not touched, so the rows that rewrite it keep working. What the
## chips say comes from `VerbCostReadout.read`, handed to `refresh`; no colour is chosen here
## beyond `PoolReadout.hue` and three tokens.

const NODE_NAME := "VerbCostChips"
## Chip node names, so a suite can find each by path.
const BODY_CHIP := "BodyChip"
const MANA_CHIP := "ManaChip"
const COOLDOWN_CHIP := "CooldownChip"
const CHIP_HEIGHT_PX := 17.0
const GAP_PX := float(UITokens.SPACE_1)
## The width of the chip column on a main or social button: "3 turns" is the widest at about 50.
const SLOT_PX := 50.0
## The room the chips take from the right of a button: the gap to the word and the column.
const RESERVE_PX := GAP_PX + SLOT_PX
## The infused row carries a number over a number, so its column is narrower ("10" is about 23).
const INFUSED_SLOT_PX := 26.0
const INFUSED_RESERVE_PX := GAP_PX + INFUSED_SLOT_PX
const BORDER_PX := 1


## Adds a chip column to `button` and returns it, or returns null and adds nothing when: the
## button has no word, it is not in the tree yet (its theme styleboxes only resolve there, and a
## default would reserve the wrong margin), `verb` is not one of the fixed thirteen, or the
## button already carries one. `with_mana` makes it an infused row's column (body over mana, no
## cooldown chip, a narrower reserve); otherwise it is body over cooldown.
static func attach(button: Button, verb: String, with_mana := false) -> Control:
	if button.text.is_empty() or not button.is_inside_tree() or not verb in VerbParams.VERB_IDS:
		return null
	if button.get_node_or_null(NODE_NAME) != null:
		return null
	var slot := INFUSED_SLOT_PX if with_mana else SLOT_PX
	var holder := VBoxContainer.new()
	holder.name = NODE_NAME
	holder.mouse_filter = Control.MOUSE_FILTER_IGNORE
	holder.alignment = BoxContainer.ALIGNMENT_CENTER
	holder.add_theme_constant_override("separation", 0)
	holder.anchor_left = 1.0
	holder.anchor_right = 1.0
	holder.anchor_top = 0.5
	holder.anchor_bottom = 0.5
	holder.offset_right = -GAP_PX
	holder.offset_left = -GAP_PX - slot
	holder.offset_top = -CHIP_HEIGHT_PX
	holder.offset_bottom = CHIP_HEIGHT_PX
	holder.grow_horizontal = Control.GROW_DIRECTION_BEGIN
	holder.add_child(_chip(BODY_CHIP, PoolReadout.hue(&"body"), PoolReadout.hue(&"body")))
	if with_mana:
		holder.add_child(_chip(MANA_CHIP, PoolReadout.hue(&"mana"), PoolReadout.hue(&"mana")))
	else:
		holder.add_child(_chip(COOLDOWN_CHIP, UITokens.BORDER, UITokens.INK_MUTED))
	button.add_child(holder)
	var reserve := INFUSED_RESERVE_PX if with_mana else RESERVE_PX
	for slot_name: String in VerbMarkButton.STYLE_SLOTS:
		var box := button.get_theme_stylebox(slot_name).duplicate() as StyleBox
		box.content_margin_right = box.get_margin(SIDE_RIGHT) + reserve
		button.add_theme_stylebox_override(slot_name, box)
	return holder


## Takes the chips off `button` and frees them at once, for a button its owner is about to
## queue-free, for the same reason `VerbMarkButton.release` does.
static func release(button: Button) -> void:
	var holder := button.get_node_or_null(NODE_NAME)
	if holder != null:
		button.remove_child(holder)
		holder.free()


## Writes `entry` (a `VerbCostReadout.read` result, or `{}`) onto `button`'s chips. A chip with
## nothing to show is hidden and takes no room. Writes only on a change, so the theme is not
## re-notified every frame.
static func refresh(button: Button, entry: Dictionary) -> void:
	var holder := button.get_node_or_null(NODE_NAME)
	if holder == null:
		return
	_show(holder, BODY_CHIP, int(entry.get("amount", 0)) > 0, body_text(entry))
	_show(holder, MANA_CHIP, int(entry.get("infusion_mana", 0)) > 0, mana_text(entry))
	_show(holder, COOLDOWN_CHIP, int(entry.get("cooldown", 0)) > 0, cooldown_text(entry))


## The body chip's words: the cost, or the rate for a stance held per second.
static func body_text(entry: Dictionary) -> String:
	var amount := int(entry.get("amount", 0))
	return ("%d/s" if entry.get("per_second", false) else "%d") % amount


## The mana chip's words: the number.
static func mana_text(entry: Dictionary) -> String:
	return str(int(entry.get("infusion_mana", 0)))


## The cooldown chip's words: "1 turn" or "N turns".
static func cooldown_text(entry: Dictionary) -> String:
	var turns := int(entry.get("cooldown", 0))
	return "%d turn%s" % [turns, "" if turns == 1 else "s"]


static func _show(holder: Node, chip_name: String, shown: bool, text: String) -> void:
	var chip := holder.get_node_or_null(chip_name) as PanelContainer
	if chip == null:
		return
	if chip.visible != shown:
		chip.visible = shown
	var label := chip.get_child(0) as Label
	if shown and label.text != text:
		label.text = text


## A cost chip for a surface outside the verb buttons (RFC 0018 H3): the same chip `attach`
## draws, hidden until its owner shows it. The skill row reuses it rather than redrawing one.
static func make_chip(chip_name: String, border: Color, text_color: Color) -> PanelContainer:
	return _chip(chip_name, border, text_color)


static func _chip(chip_name: String, border: Color, text_color: Color) -> PanelContainer:
	var chip := PanelContainer.new()
	chip.name = chip_name
	chip.visible = false
	chip.mouse_filter = Control.MOUSE_FILTER_IGNORE
	chip.size_flags_horizontal = Control.SIZE_SHRINK_END
	chip.custom_minimum_size.y = CHIP_HEIGHT_PX
	var ground := StyleBoxFlat.new()
	ground.bg_color = UITokens.GROUND_DEEP
	ground.border_color = border
	ground.set_border_width_all(BORDER_PX)
	ground.content_margin_left = UITokens.SPACE_1
	ground.content_margin_right = UITokens.SPACE_1
	ground.content_margin_top = 0.0
	ground.content_margin_bottom = 0.0
	chip.add_theme_stylebox_override("panel", ground)
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", UITokens.FONT_CAPTION)
	label.add_theme_color_override("font_color", text_color)
	chip.add_child(label)
	return chip
