extends Node2D
## THROWAWAY (RFC 0018 P1, #1074, D-PROOF). A proof sheet for the thirteen verb
## marks, the two modifier marks and three composed sigils, drawn at 16, 24 and
## 32 px so the operator can judge legibility. Nothing here is kept: the real
## marks become contract data in S1 and are drawn by B1. No shipped scene may
## reference this script or its scene.

const SLATE := Color("1a1e26")
const INK := Color("e8e2d2")
const INK_MUTED := Color("8d93a0")
const INK_FRAME := Color("6d7482")

const SIZES: Array[int] = [16, 24, 32]
const VERBS: Array[String] = [
	"dodge",
	"strike",
	"block",
	"parry",
	"sprint",
	"jump",
	"crouch",
	"sneak",
	"observe",
	"persuade",
	"intimidate",
	"deceive",
	"soothe",
]
const MODIFIERS: Array[String] = ["count", "condition"]
const SIGILS: Array[Dictionary] = [
	{"label": "dodge, strike", "verbs": ["dodge", "strike"], "mod": ""},
	{"label": "dodge x3", "verbs": ["dodge"], "mod": "count"},
	{"label": "jump +cond", "verbs": ["jump"], "mod": "condition"},
]

const MARGIN := 6.0
const CELL_W := 58.0
const LABEL_H := 13.0
const LABEL_SIZE := 10
const FRAME_PAD := 3.0
const MOD_SCALE := 0.7

## Each mark is a list of strokes in a unit box, y down. "l" is a polyline,
## "a" is an arc [cx, cy, r, from_deg, to_deg], "d" is a dot [x, y, r].
var _marks: Dictionary = {
	# A straight path that swings wide and carries on.
	"dodge":
	[
		{"l": [0.36, 0.95, 0.36, 0.78]},
		{"a": [0.36, 0.5, 0.28, 90.0, -90.0]},
		{"l": [0.36, 0.22, 0.36, 0.05]},
	],
	# A thrust: one long line ending in a point.
	"strike":
	[
		{"l": [0.12, 0.88, 0.88, 0.12]},
		{"l": [0.55, 0.12, 0.88, 0.12, 0.88, 0.45]},
	],
	# A body set behind a wall.
	"block":
	[
		{"l": [0.46, 0.08, 0.8, 0.08, 0.8, 0.92, 0.46, 0.92]},
		{"d": [0.28, 0.5, 0.11]},
	],
	# Two blades crossing.
	"parry":
	[
		{"l": [0.12, 0.12, 0.88, 0.88]},
		{"l": [0.88, 0.12, 0.12, 0.88]},
	],
	# Fast and forward.
	"sprint":
	[
		{"l": [0.14, 0.2, 0.46, 0.5, 0.14, 0.8]},
		{"l": [0.52, 0.2, 0.84, 0.5, 0.52, 0.8]},
	],
	# Filled in _ready(): a leap from a planted foot.
	"jump": [],
	# The body pressed down onto the ground.
	"crouch":
	[
		{"l": [0.1, 0.9, 0.9, 0.9]},
		{"l": [0.24, 0.46, 0.5, 0.78, 0.76, 0.46]},
	],
	# Soft, separate footfalls.
	"sneak":
	[
		{"d": [0.16, 0.78, 0.11]},
		{"d": [0.5, 0.5, 0.11]},
		{"d": [0.84, 0.22, 0.11]},
	],
	# An eye.
	"observe":
	[
		{"a": [0.5, 0.5, 0.36, 0.0, 360.0]},
		{"d": [0.5, 0.5, 0.1]},
	],
	# Two bodies finding common ground.
	"persuade":
	[
		{"a": [0.33, 0.5, 0.27, 0.0, 360.0]},
		{"a": [0.67, 0.5, 0.27, 0.0, 360.0]},
	],
	# A sudden jagged lunge.
	"intimidate": [{"l": [0.68, 0.05, 0.26, 0.54, 0.74, 0.46, 0.32, 0.95]}],
	# A feint: the shown path is not the one taken.
	"deceive":
	[
		{"l": [0.5, 0.94, 0.5, 0.55, 0.86, 0.12]},
		{"d": [0.18, 0.16, 0.1]},
	],
	# Filled in _ready(): a motion that settles.
	"soothe": [],
	"count":
	[
		{"l": [0.15, 0.15, 0.15, 0.85]},
		{"l": [0.5, 0.15, 0.5, 0.85]},
		{"l": [0.85, 0.15, 0.85, 0.85]},
	],
	"condition": [{"l": [0.5, 0.12, 0.88, 0.5, 0.5, 0.88, 0.12, 0.5, 0.5, 0.12]}],
}


func _ready() -> void:
	_marks["jump"] = [{"l": _jump_points()}, {"d": [0.14, 0.86, 0.09]}]
	_marks["soothe"] = [{"l": _soothe_points()}]
	get_viewport().size_changed.connect(queue_redraw)


func _draw() -> void:
	var view := get_viewport_rect().size
	draw_rect(Rect2(Vector2.ZERO, view), SLATE)
	var font := ThemeDB.fallback_font
	var y := MARGIN
	for mark_size: int in SIZES:
		draw_string(
			font,
			Vector2(MARGIN, y + LABEL_SIZE),
			"%d px" % mark_size,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1,
			LABEL_SIZE,
			INK_MUTED
		)
		y += LABEL_H + 2.0
		y = _draw_band(mark_size, y, view.x) + 8.0


## Draws one size band, wrapping when the row is full. Returns the y below it.
func _draw_band(mark_size: int, top: float, view_w: float) -> float:
	var row_h := mark_size + FRAME_PAD * 2.0 + LABEL_H + 4.0
	var x := MARGIN
	var y := top
	var sigil_widths: Array[float] = []
	var total := CELL_W * (VERBS.size() + MODIFIERS.size())
	for sigil: Dictionary in SIGILS:
		var w: float = maxf(_sigil_width(sigil, mark_size) + 14.0, 78.0)
		sigil_widths.append(w)
		total += w
	var one_row := total <= view_w - MARGIN * 2.0
	for verb: String in VERBS:
		if x + CELL_W > view_w - MARGIN:
			x = MARGIN
			y += row_h
		_draw_cell(verb, verb, x, y, mark_size)
		x += CELL_W
	if not one_row:
		x = MARGIN
		y += row_h
	for modifier: String in MODIFIERS:
		_draw_cell(modifier, modifier, x, y, mark_size)
		x += CELL_W
	for i: int in SIGILS.size():
		if x + sigil_widths[i] > view_w - MARGIN:
			x = MARGIN
			y += row_h
		_draw_sigil(SIGILS[i], x, y, mark_size, sigil_widths[i])
		x += sigil_widths[i]
	return y + row_h


func _draw_cell(mark: String, label: String, x: float, y: float, mark_size: int) -> void:
	var origin := Vector2(x + (CELL_W - mark_size) * 0.5, y + FRAME_PAD).round()
	_draw_mark(mark, origin, mark_size, INK)
	_draw_label(label, x, y + FRAME_PAD * 2.0 + mark_size, CELL_W)


func _draw_sigil(sigil: Dictionary, x: float, y: float, mark_size: int, cell_w: float) -> void:
	var inner := _sigil_width(sigil, mark_size)
	var left := roundf(x + (cell_w - inner) * 0.5)
	var frame := Rect2(left + 0.5, roundf(y) + 0.5, inner, mark_size + FRAME_PAD * 2.0)
	draw_rect(frame, INK_FRAME, false, 1.0)
	var cursor := left + FRAME_PAD
	var verbs: Array = sigil["verbs"]
	for verb: String in verbs:
		_draw_mark(verb, Vector2(cursor, roundf(y) + FRAME_PAD), mark_size, INK)
		cursor += mark_size + 2.0
	var modifier: String = sigil["mod"]
	if modifier != "":
		var mod_size := mark_size * MOD_SCALE
		var mod_origin := Vector2(cursor, roundf(y) + FRAME_PAD + mark_size - mod_size)
		_draw_mark(modifier, mod_origin.round(), mod_size, INK)
	_draw_label(sigil["label"], x, y + FRAME_PAD * 2.0 + mark_size, cell_w)


func _sigil_width(sigil: Dictionary, mark_size: int) -> float:
	var verbs: Array = sigil["verbs"]
	var w := FRAME_PAD * 2.0 + verbs.size() * mark_size + (verbs.size() - 1) * 2.0
	if sigil["mod"] != "":
		w += 2.0 + roundf(mark_size * MOD_SCALE)
	return w


func _draw_label(text: String, x: float, y: float, width: float) -> void:
	draw_string(
		ThemeDB.fallback_font,
		Vector2(x, y + LABEL_SIZE + 1.0),
		text,
		HORIZONTAL_ALIGNMENT_CENTER,
		width,
		LABEL_SIZE,
		INK_MUTED
	)


func _draw_mark(mark: String, origin: Vector2, mark_size: float, ink: Color) -> void:
	var width := maxf(1.0, mark_size / 16.0 * 1.1)
	var strokes: Array = _marks[mark]
	for stroke: Dictionary in strokes:
		if stroke.has("l"):
			var flat: Array = stroke["l"]
			var points := PackedVector2Array()
			for i: int in range(0, flat.size(), 2):
				points.append(origin + Vector2(flat[i], flat[i + 1]) * mark_size)
			draw_polyline(points, ink, width, true)
		elif stroke.has("a"):
			var arc: Array = stroke["a"]
			draw_arc(
				origin + Vector2(arc[0], arc[1]) * mark_size,
				arc[2] * mark_size,
				deg_to_rad(arc[3]),
				deg_to_rad(arc[4]),
				24,
				ink,
				width,
				true
			)
		elif stroke.has("d"):
			var dot: Array = stroke["d"]
			var radius := maxf(1.2, dot[2] * mark_size)
			draw_circle(origin + Vector2(dot[0], dot[1]) * mark_size, radius, ink, true, -1.0, true)


func _jump_points() -> Array:
	var flat: Array = []
	for i: int in 17:
		var t := i / 16.0
		var x := lerpf(0.14, 0.86, t)
		var u := (x - 0.5) / 0.36
		flat.append(x)
		flat.append(0.86 - 0.72 * (1.0 - u * u))
	return flat


func _soothe_points() -> Array:
	var flat: Array = []
	for i: int in 33:
		var t := i / 32.0
		flat.append(lerpf(0.06, 0.94, t))
		flat.append(0.5 - 0.44 * (1.0 - t) * sin(TAU * 1.5 * t))
	return flat
