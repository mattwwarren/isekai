extends Control
## RFC 0018 B1 capture harness (#1083). A sheet of the real `VerbMark` control: the thirteen
## verb marks and the two modifier marks at 16, 24 and 32 px, in the cell layout of P1's proof
## sheet (`tools/marks_proof`, round 3), so a capture lines up with P1's accepted one cell for
## cell. Nothing here draws a mark: every cell is a `VerbMark` node, so the capture shows what
## the shipped control draws from the shipped data. The sigil frames of P1's sheet are B2's and
## are not drawn here. No shipped scene may reference this script or its scene.

const SIZES: Array[int] = [16, 24, 32]
const MARGIN := 6.0
const CELL_W := 58.0
const LABEL_H := 13.0
const LABEL_SIZE := 10
const FRAME_PAD := 3.0
## P1's sheet drew three sigil frames after the modifiers and started the modifiers on a new
## row whenever those would not all fit one row. They are not drawn here (B2), so their room is
## reserved as P1's narrowest three, to keep every cell where P1 put it.
const SIGIL_RESERVE_PX := 234.0

var _cells: Array[Dictionary] = []


func _ready() -> void:
	get_viewport().size_changed.connect(_lay_out)
	_lay_out()


func _lay_out() -> void:
	for child: Node in get_children():
		child.queue_free()
	_cells.clear()
	var view := get_viewport_rect().size
	var keys: Array = ContractLoader.verbs().duplicate()
	var modifiers := MarkCatalog.modifier_keys()
	var y := MARGIN
	for mark_px: int in SIZES:
		_cells.append({"text": "%d px" % mark_px, "x": MARGIN, "y": y, "w": -1.0})
		y += LABEL_H + 2.0
		y = _place_band(keys, modifiers, mark_px, y, view.x) + 8.0
	queue_redraw()


## Places one size band, wrapping when the row is full. Returns the y below it.
func _place_band(verbs: Array, modifiers: Array, mark_px: int, top: float, view_w: float) -> float:
	var row_h := mark_px + FRAME_PAD * 2.0 + LABEL_H + 4.0
	var x := MARGIN
	var y := top
	var one_row := (
		CELL_W * (verbs.size() + modifiers.size()) + SIGIL_RESERVE_PX <= view_w - MARGIN * 2.0
	)
	var keys: Array = verbs.duplicate()
	keys.append_array(modifiers)
	for key: String in keys:
		var starts_modifiers: bool = key == modifiers[0] and not one_row
		if starts_modifiers or x + CELL_W > view_w - MARGIN:
			x = MARGIN
			y += row_h
		var mark := VerbMark.new()
		mark.set_mark(key, mark_px)
		mark.position = Vector2(x + (CELL_W - mark_px) * 0.5, y + FRAME_PAD).round()
		add_child(mark)
		_cells.append({"text": key, "x": x, "y": y + FRAME_PAD * 2.0 + mark_px + 1.0, "w": CELL_W})
		x += CELL_W
	return y + row_h


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, get_viewport_rect().size), UITokens.GROUND_PANEL)
	var font := ThemeDB.fallback_font
	for cell: Dictionary in _cells:
		var width: float = cell["w"]
		draw_string(
			font,
			Vector2(cell["x"], float(cell["y"]) + LABEL_SIZE),
			cell["text"],
			HORIZONTAL_ALIGNMENT_LEFT if width < 0.0 else HORIZONTAL_ALIGNMENT_CENTER,
			width,
			LABEL_SIZE,
			UITokens.INK_MUTED
		)
