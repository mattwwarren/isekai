extends Control
## RFC 0018 B2 capture harness. Two layouts, one script:
##   "sheet": the five frames and the fallback at 16, 24 and 32 px, then the ten shipped motifs.
##   "bar":   a bar-shaped strip of real buttons, each carrying its sigil beside its word.
## Every sigil comes from the real `SkillSigil.compose` and the real `SigilView` (or
## `SigilButton`), so the capture shows what ships. Nothing here draws a sigil or a frame. The bar
## is NOT the real `BattleActionMenu`, which has no skill row until H3 (#1087); it copies the bar's
## width, margin and button size only. No shipped scene may reference this script or its scene.

const SIZES: Array[int] = [16, 24, 32]
const MARGIN := 12.0
const CELL_W := 150.0
const BAND_H := 40.0
const LABEL_H := 18.0

@export_enum("sheet", "bar") var layout := "sheet"


func _ready() -> void:
	var ground := ColorRect.new()
	ground.color = UITokens.GROUND_PANEL
	ground.set_anchors_preset(Control.PRESET_FULL_RECT)
	ground.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(ground)
	if layout == "bar":
		_build_bar()
	else:
		_build_sheet()


func _build_sheet() -> void:
	var y := MARGIN
	for size_px: int in SIZES:
		y = _band(size_px, y)
	y = _motif_band(y)


## One band at `size_px`: a caption, then a cell per form and one for the fallback.
func _band(size_px: int, y: float) -> float:
	_label("%d px" % size_px, Vector2(MARGIN, y))
	var x := MARGIN + 60.0
	var specimens: Array = []
	for form: String in SkillSigil.forms():
		specimens.append([form, _form_skill(form)])
	specimens.append(["fallback", {"trigger": "", "effects": [{}]}])
	for pair: Array in specimens:
		_cell(str(pair[0]), pair[1], size_px, Vector2(x, y))
		x += CELL_W
	return y + BAND_H + MARGIN


## The ten shipped motifs at 16 px, each beside its id as a stand-in for the skill name.
func _motif_band(y: float) -> float:
	var x := MARGIN
	for id: String in MotifCatalog.motif_ids():
		_cell(id.replace("_", " "), {"trigger": id, "effects": [{}]}, 16, Vector2(x, y))
		x += CELL_W
		if x > 1000.0:
			x = MARGIN
			y += BAND_H
	return y + BAND_H + MARGIN


## A skill that composes the given form's frame on the dodge-then-strike trigger.
func _form_skill(form: String) -> Dictionary:
	var effect: Dictionary = {} if form == SkillSigil.SIMPLE else {"form": form}
	return {"trigger": "dodge_then_strike", "effects": [effect]}


func _cell(caption: String, skill: Dictionary, size_px: int, at: Vector2) -> void:
	var view := SigilView.new()
	view.set_sigil(SkillSigil.compose(skill), size_px)
	view.position = at
	add_child(view)
	_label(caption, at + Vector2(0.0, size_px + 8.0))


func _label(text: String, at: Vector2) -> void:
	var label := Label.new()
	label.text = text
	label.position = at
	label.add_theme_font_size_override("font_size", UITokens.FONT_CAPTION)
	label.add_theme_color_override("font_color", UITokens.INK_MUTED)
	add_child(label)


func _build_bar() -> void:
	var strip := ColorRect.new()
	strip.color = UITokens.GROUND_PANEL
	# A ground for the motif buttons, viewport-wide and two lines tall, copying the bar's margin
	# and button size (#1169): the real bar sizes itself from its content now, so it has no size.
	strip.size = Vector2(
		size.x - 2.0 * BattleActionMenu.PANEL_MARGIN_PX,
		(
			2.0 * BattleActionMenu.BUTTON_HEIGHT_PX
			+ UITokens.SPACE_1
			+ 2.0 * BattleActionMenu.PANEL_MARGIN_PX
		)
	)
	strip.position = Vector2(
		(size.x - strip.size.x) * 0.5, size.y - strip.size.y - BattleActionMenu.PANEL_MARGIN_PX
	)
	add_child(strip)
	var flow := HFlowContainer.new()
	flow.add_theme_constant_override("h_separation", UITokens.SPACE_2)
	flow.add_theme_constant_override("v_separation", UITokens.SPACE_1)
	flow.position = Vector2(BattleActionMenu.PANEL_MARGIN_PX, BattleActionMenu.PANEL_MARGIN_PX)
	flow.size = (
		strip.size
		- Vector2(BattleActionMenu.PANEL_MARGIN_PX * 2.0, BattleActionMenu.PANEL_MARGIN_PX * 2.0)
	)
	strip.add_child(flow)
	var forms := SkillSigil.forms()
	var index := 0
	for id: String in MotifCatalog.motif_ids():
		var button := Button.new()
		button.text = id.replace("_", " ")
		button.custom_minimum_size = Vector2(
			BattleActionMenu.BUTTON_WIDTH_PX, BattleActionMenu.BUTTON_HEIGHT_PX
		)
		flow.add_child(button)
		var form: String = forms[index % forms.size()]
		SigilButton.attach(
			button,
			{"trigger": id, "effects": [{} if form == SkillSigil.SIMPLE else {"form": form}]}
		)
		index += 1
