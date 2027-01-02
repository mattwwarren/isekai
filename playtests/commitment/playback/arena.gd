class_name PracticeArena
extends Control

## Presentation clock only. D-TURN keeps all combat decisions in the resolver.
signal picked(id: String, quick: bool)
signal placed(point: Vector2, quick: bool)
signal landed(event: Dictionary)
signal finished

const INK := Color("10171e")
const GOLD := Color("e9bc72")
const JADE := Color("79dacc")
const RED := Color("ef7867")
const IVORY := Color("fff0cf")
const MISS_LABELS := {Practice.EMPTY: "Empty", Practice.SHORTFALL: "Shortfall"}
const SERIF := preload("res://assets/fonts/SourceSerif4-Regular.ttf")
const SANS := preload("res://assets/fonts/Inter-Regular.ttf")

const STRIP_PITCH := 50.0
const LOG_HEIGHT := 50.0

var place_mode := false
var _cursor := Vector2.ZERO
var _estimates := {}
var _active := false
var _fixture := Practice.REVISION
var _flashes := []
var _review := {}
var _extent := 0.0
var _wave := false
var _positions := {}
var _player := Vector2.ZERO
var _camera := Transform2D.IDENTITY
var _flash := {}
var _hp: Dictionary
var _marks: Array
var _trace: Array
var _playing := false
var _tick := 0.0
var _until := 0
var _rate := 1.0
var _next := 0
var _hover := ""


func _ready() -> void:
	clip_contents = true
	resized.connect(_fit)
	mouse_exited.connect(_highlight.bind(""))


func reset(state: Dictionary) -> void:
	_tick = state.tick
	_fixture = state.fixture
	_wave = state.fixture != Practice.REVISION
	_active = state.incoming
	place_mode = false
	_estimates.clear()
	_extent = state.player_extent
	_review = {}
	_flashes.clear()
	_player = state.get("player", Vector2.ZERO)
	_positions = state.positions.duplicate()
	_flash = {}
	_hp = state.hp.duplicate()
	_trace = []
	_marks = []
	_playing = false
	_highlight("")
	_fit()


func set_place(enabled: bool) -> void:
	place_mode = enabled
	_cursor = _player
	_fit()


func move_cursor(direction: Vector2i) -> void:
	if place_mode and not _playing:
		_cursor += Vector2(direction) * Practice.PITCH
		_fit()


func pick_cursor() -> void:
	if place_mode and not _playing:
		placed.emit(_cursor, false)


func review(hit: Dictionary) -> void:
	_review = hit
	_fit()


func show_marks(marks: Array, keep_evidence := false, estimates := {}) -> void:
	_estimates = estimates.duplicate()
	_review = {}
	if not keep_evidence:
		_flashes.clear()
	_marks = marks.duplicate(true)
	_fit()
	queue_redraw()


func play(trace: Array, start_tick: int, end_tick: int, rate: float = 1.0) -> void:
	_flashes.clear()
	_trace = trace.duplicate(true)
	_flash = {}
	_estimates.clear()
	_review = {}
	if _wave:
		_marks = []
	_next = 0
	_tick = start_tick
	_until = end_tick
	_rate = rate
	_playing = true
	_highlight("")
	_fit()


func elapsed_tick() -> float:
	return _tick


# D-WALL: delta advances presentation only. Consume every crossed phase in
# witness order, even when a single frame spans several simultaneous rows.
func _process(delta: float) -> void:
	if not _playing:
		return
	_tick = minf(_until, _tick + delta * _rate * 1000.0)
	while _next < _trace.size() and _tick >= _trace[_next].tick:
		var event: Dictionary = _trace[_next]
		_next += 1
		if _active:
			_observe(event)
		elif event.has("hp"):
			_hp[event.target] = event.hp
			_flash = event
		elif event.phase == "arrival":
			if event.actor == "you":
				_player = event.position
			else:
				_positions[event.actor] = event.position
		_fit()
		landed.emit(event)
	queue_redraw()
	if _tick >= _until:
		_playing = false
		_trace = []
		_marks = []
		finished.emit()


func _observe(event: Dictionary) -> void:
	match event.phase:
		"sight":
			if event.outcome == "lost":
				_hp.erase(event.actor)
				_positions.erase(event.actor)
			else:
				_positions[event.actor] = event.position
				_hp[event.actor] = event.hp
		"arrival":
			if event.actor == "you":
				_player = event.position
			else:
				_positions[event.actor] = event.position
		"impact":
			if event.has("hp") and event.target != "you":
				_hp[event.target] = event.hp
		"defeat":
			if event.actor != "you":
				_hp[event.actor] = 0.0
	if (
		event.phase
		in [
			"debt",
			"release",
			"pull",
			"impact",
			"reaction",
			"rung",
			"arrival",
			"defeat",
			"trigger",
			"defense",
			"return"
		]
	):
		_flashes.append(event)


func _unit() -> float:
	return minf(size.x / 600.0, size.y / 560.0)


func target_center(id: String) -> Vector2:
	if _wave:
		return _camera * _positions[id]
	var offset: Vector2 = Practice.POSITIONS[id]
	return size * 0.5 + offset.normalized() * 183.0 * _unit()


func badge_rect(id: String) -> Rect2:
	return Rect2(_badge(id) - Vector2(22, 22), Vector2(44, 44))


func _badge(id: String) -> Vector2:
	if _wave:
		return Vector2(size.x * 0.5 + (Practice.RANK.find(id) - 4) * STRIP_PITCH, 26)
	return target_center(id) + Vector2.RIGHT * (55 if id != "A" else -55) * _unit()


func _highlight(id: String) -> void:
	_hover = id
	mouse_default_cursor_shape = CURSOR_POINTING_HAND if id else CURSOR_ARROW
	queue_redraw()


func _fit() -> void:
	if not _wave:
		return
	# Keep the opening formation in frame as the rank closes. Extend that
	# frame only with witnessed positions and the player's own projection.
	var corner := Vector2(-4 * Practice.SPACING, Practice.FRONT_Y)
	var world := Rect2(corner, Vector2(-corner.x * 2, -corner.y)).expand(_player)
	for id: String in _positions:
		if _hp[id] > 0:
			world = world.expand(_positions[id])
	for mark: Dictionary in _marks:
		world = world.expand(mark.to)
		if mark.has("evade"):
			world = world.expand(mark.from + Vector2(mark.evade) * Practice.PITCH)
	if not _review.is_empty():
		world = world.expand(_review.origin).expand(_review.position)
		if _review.has("observed"):
			world = world.expand(_review.observed)
	if place_mode and not _playing:
		world = world.expand(_cursor)
	for point: Vector2 in _estimates.values():
		world = world.expand(point)
	var field := Rect2(26, 98, size.x - 52, size.y - 124 - LOG_HEIGHT)
	var zoom := minf(
		STRIP_PITCH / Practice.SPACING,
		minf(field.size.x / world.size.x, field.size.y / world.size.y)
	)
	_camera = Transform2D(0, Vector2.ONE * zoom, 0, field.get_center() - world.get_center() * zoom)
	queue_redraw()


func _radius(id: String) -> float:
	var center := target_center(id)
	var nearest := minf(48, center.distance_to(_camera * _player))
	for other: String in _hp:
		if other != id and _hp[other] > 0:
			nearest = minf(nearest, center.distance_to(target_center(other)))
	return nearest * 0.47


func _pick_at(point: Vector2) -> String:
	var found := ""
	for id: String in _hp:
		if _hp[id] <= 0:
			continue
		var radius := _radius(id) if _wave else 46 * _unit()
		var badge := (
			badge_rect(id).has_point(point) if _wave else point.distance_to(_badge(id)) < 20
		)
		if point.distance_to(target_center(id)) < radius or badge:
			if found:
				return ""
			found = id
	return found


func _gui_input(event: InputEvent) -> void:
	if _playing or event.is_canceled():
		return
	if place_mode and _active:
		if event is InputEventScreenTouch and event.pressed:
			placed.emit(_camera.affine_inverse() * event.position, false)
		elif (
			event is InputEventMouseButton
			and event.pressed
			and event.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT]
		):
			placed.emit(
				_camera.affine_inverse() * event.position, event.button_index == MOUSE_BUTTON_RIGHT
			)
		return
	if event is InputEventScreenTouch:
		if event.pressed:
			var id := _pick_at(event.position)
			if id:
				picked.emit(id, false)
	elif event is InputEventMouse:
		var target := _pick_at(event.position)
		_highlight(target)
		if target and event is InputEventMouseButton and event.pressed:
			if event.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT]:
				picked.emit(target, event.button_index == MOUSE_BUTTON_RIGHT)


func _draw() -> void:
	if (_hp.is_empty() and not _active) or _unit() <= 0:
		return
	var center := size * 0.5
	var u := _unit()
	_chamber(center, u)
	if _wave:
		_draw_wave()
		return
	for id: String in _hp:
		var point := target_center(id)
		if _hp[id] > 0:
			_fighter(point, u, id)
		else:
			_fallen(point, u)
		_label(_badge(id), id, IVORY if _hp[id] > 0 else Color("77838a"), true)
	if _playing:
		for event: Dictionary in _marks:
			if _tick >= event.start and _tick < event.end:
				_strike(center, u, event)
				return
	_fighter(center, u * 1.14, "")
	if not _playing:
		_aim(center, u)


func role(id: String) -> String:
	if _fixture in Practice.PASSAGES and id == "A":
		return "Guard"
	if _fixture in Practice.CROSSINGS and id == "B":
		return "Ally"
	return ""


func _lane() -> void:
	var extent := _extent * _camera.get_scale().x
	var entrance := _camera * Vector2.ZERO
	var exit := _camera * Vector2(2 * Practice.PITCH, 0)
	var wall := _camera * Practice.wall(_fixture)
	for side: int in [-1, 1]:
		var offset := Vector2.DOWN * extent * side
		draw_line(entrance + offset, exit + offset, JADE, 1.5)
	draw_rect(Rect2(wall, Vector2.ZERO).grow(extent), Color("645746"))
	draw_rect(Rect2(wall, Vector2.ZERO).grow(extent), IVORY, false, 2)
	draw_string(SANS, wall + Vector2(extent + 9, -6), "Wall", 0, -1, 14, IVORY)
	draw_string(SANS, entrance + Vector2(-62, 5), "Lane", 0, -1, 14, JADE)


func _draw_wave() -> void:
	var hero := _camera * _player
	if place_mode and not _playing:
		draw_circle(_camera * _cursor, 11, IVORY, false, 2)
		_word(_camera * _cursor, "Place")
	for id: String in _estimates:
		var estimate: Vector2 = _camera * _estimates[id]
		draw_dashed_line(target_center(id), estimate, JADE, 2)
	var radius := 23.0
	if _fixture in Practice.PASSAGES:
		_lane()
		radius = minf(radius, _extent * _camera.get_scale().x)
	var numbers := {}
	var order := 0
	for mark: Dictionary in _marks:
		var locked: bool = mark.get("locked", false) or mark.start < _tick
		if not locked:
			order += 1
		var start: Vector2 = _camera * mark.from
		var tint := RED if mark.get("outside", false) else GOLD
		if mark.kind == "reserve":
			draw_circle(start, 25, JADE, false, 2, true)
			if mark.has("evade"):
				var tip: Vector2 = _camera * (mark.from + Vector2(mark.evade) * Practice.PITCH)
				draw_dashed_line(start, tip, JADE, 3, 4)
				for turn in [-0.6, 0.6]:
					draw_line(tip, tip + tip.direction_to(start).rotated(turn) * 10, JADE, 3, true)
		elif mark.kind in ["step", "dodge"]:
			var end: Vector2 = _camera * mark.to
			draw_dashed_line(start, end, tint, 2.5, 4)
			draw_circle(end, 5, tint, false, 2, true)
		elif mark.kind == "strike":
			if mark.get("pulled", false) or mark.impact < _tick:
				continue
			if _active:
				_arc(start, mark, tint, not locked or mark.release > _tick)
				draw_circle(_camera * mark.last, 6, tint, false, 2, true)
			else:
				draw_line(start, target_center(mark.target), Color(tint, 0.6), 2, true)
			if mark.has("target"):
				numbers[mark.target] = (
					numbers.get(mark.target, "") + ("•" if locked else str(order))
				)
	for id: String in _hp:
		if _hp[id] <= 0:
			continue
		var point := target_center(id)
		var r := _radius(id)
		if _fixture in Practice.PASSAGES:
			r = minf(r, _extent * _camera.get_scale().x)
		radius = minf(radius, hero.distance_to(point) * 0.47)
		_fighter(point, r / 43, id)
		var badge := badge_rect(id)
		if role(id):
			var ally := role(id) == "Ally"
			var tint := JADE if ally else GOLD
			draw_string(
				SANS, badge.end + Vector2(12, -15), "%s %s" % [role(id), id], 0, -1, 15, tint
			)
			if ally:
				draw_arc(point, r + 3, 0, TAU, 32, tint, 2, true)
			else:
				draw_rect(Rect2(point, Vector2.ZERO).grow(r), tint, false, 2)
		draw_rect(badge, Color("20343b") if _hover == id else INK)
		draw_rect(badge, GOLD if numbers.has(id) else Color("50616a"), false, 1)
		draw_string(
			SERIF, badge.position + Vector2(0, 30), id, HORIZONTAL_ALIGNMENT_CENTER, 44, 23, IVORY
		)
		if numbers.has(id):
			draw_string(
				SANS,
				badge.position + Vector2(0, 60),
				numbers[id],
				HORIZONTAL_ALIGNMENT_CENTER,
				44,
				13,
				GOLD
			)
		var px := clampi(floori(r * 1.3), 1, 14)
		draw_circle(point, minf(10, r), INK)
		draw_string(
			SANS, point + Vector2(-r, px * 0.36), id, HORIZONTAL_ALIGNMENT_CENTER, 2 * r, px, IVORY
		)
	_fighter(hero, radius / 43, "")
	if _active:
		_draw_evidence()
	if _playing and not _flash.is_empty() and _tick - _flash.tick < 170:
		var point: Vector2 = _camera * _flash.position
		var color := GOLD if _flash.outcome == Practice.HIT else RED
		draw_line(hero, point, color, 3, true)
		draw_circle(point, 20, color, false, 2, true)
		if _flash.outcome == Practice.DEFLECTED:
			_word(point, "Deflected")
	for label: Dictionary in estimate_layout().values():
		var box: Rect2 = label.box
		var point: Vector2 = label.point
		var end := point.clamp(box.position, box.end)
		draw_line(point + point.direction_to(end) * 6, end, JADE, 1.5, true)
		draw_circle(point, 6, INK, false, 4, true)
		draw_circle(point, 6, JADE, false, 2, true)
		draw_rect(box, INK)
		draw_string(
			SANS, box.position + Vector2(4, 2 + SANS.get_ascent(13)), label.text, 0, -1, 13, JADE
		)


## Camera and hit areas are independent of caption placement.
func estimate_layout() -> Dictionary:
	var labels := {}
	if _estimates.is_empty():
		return labels
	var field := Rect2(2, 68, size.x - 4, size.y - 70 - LOG_HEIGHT)
	var avoid := [Rect2(_camera * _player, Vector2.ZERO).grow(26)]
	for id: String in _hp:
		if _hp[id] > 0:
			avoid.append(Rect2(target_center(id), Vector2.ZERO).grow(_radius(id) + 5))
	for at: Vector2 in _estimates.values():
		avoid.append(Rect2(_camera * at, Vector2.ZERO).grow(9))
	var ids := _estimates.keys()
	ids.sort()
	for id: String in ids:
		var point: Vector2 = _camera * _estimates[id]
		var text := "Est. " + id
		var bounds := SANS.get_string_size(text, 0, -1, 13).ceil() + Vector2(8, 4)
		var box := _label_box(field, point, bounds, avoid)
		if box.has_area():
			labels[id] = {"box": box, "point": point, "text": text}
			avoid.append(box.grow(2))
	return labels


func _label_box(field: Rect2, point: Vector2, bounds: Vector2, avoid: Array) -> Rect2:
	var offset := bounds * 0.5
	for radius in [12, 24, 40, 60]:
		for axis: Vector2 in [
			Vector2.DOWN,
			Vector2.UP,
			Vector2.LEFT,
			Vector2.RIGHT,
			Vector2(-1, 1),
			Vector2(1, 1),
			Vector2(-1, -1),
			Vector2(1, -1)
		]:
			var box := Rect2(
				(point + axis * (offset + Vector2.ONE * radius) - offset).round(), bounds
			)
			if field.encloses(box) and not avoid.any(box.intersects):
				return box
	for y in range(int(field.position.y), int(field.end.y - bounds.y) + 1, 2):
		for x in range(int(field.position.x), int(field.end.x - bounds.x) + 1, 2):
			var box := Rect2(Vector2(x, y), bounds)
			if not avoid.any(box.intersects):
				return box
	return Rect2()


func _arc(start: Vector2, event: Dictionary, tint: Color, estimate: bool) -> void:
	var radius: float = (event.reach + _extent) * _camera.get_scale().x
	var tip: Vector2 = start + event.aim * radius
	var angle: float = event.aim.angle()
	if estimate:
		draw_dashed_line(start, tip, tint, 2, 4)
	else:
		draw_line(start, tip, tint, 3, true)
	draw_arc(start, radius, angle - PracticeAim.TURN, angle + PracticeAim.TURN, 24, tint, 2, true)


func _draw_evidence() -> void:
	if not _review.is_empty():
		_arc(_camera * _review.origin, _review, GOLD, false)
		if _review.has("observed"):
			var center: Vector2 = _camera * _review.observed
			draw_rect(
				Rect2(center, Vector2.ZERO).grow(_extent * _camera.get_scale().x), IVORY, false, 2
			)
			_word(center, "%s at %d" % [_review.intended, _review.tick])
		if _review.target:
			draw_circle(_camera * _review.position, 17, JADE, false, 2, true)
		return
	for event: Dictionary in _flashes:
		if _tick - event.tick > 270:
			continue
		var at: Vector2 = _camera * event.position
		if event.phase == "debt":
			_word(at, "Recover")
		elif event.outcome == "Overshoot":
			_word(at, "Overshoot")
		elif event.phase == "pull":
			_word(at, event.outcome.capitalize())
		elif event.phase == "trigger":
			var side := Vector2(event.side)
			draw_arc(at, 27, side.angle() - 0.8, side.angle() + 0.8, 16, JADE, 4, true)
		elif event.phase == "defense":
			var color := JADE if event.outcome.ends_with("succeeded") else RED
			draw_circle(at, 26, color, false, 3, true)
		elif event.phase == "return":
			_arc(at, event, JADE, true)
		elif event.phase == "release":
			_arc(at, event, GOLD if event.actor == "you" else RED, false)
			if event.actor != "you":
				_word(at, "Strike")
		elif event.phase == "impact":
			var hit: bool = event.outcome == Practice.HIT
			if event.target == "":
				at += event.aim * (event.reach + _extent) * _camera.get_scale().x
			draw_circle(at, 15, JADE if hit else RED, false, 2, true)
			if event.outcome == Practice.DEFLECTED:
				_word(at, "Deflected")
			if event.outcome in [Practice.EMPTY, Practice.SHORTFALL]:
				_word(at, "Miss" if event.outcome == Practice.EMPTY else "Tired")
		elif event.phase in ["reaction", "rung", "defeat"] or event.outcome == "blocked":
			_word(at, event.outcome.capitalize())


func _word(at: Vector2, caption: String) -> void:
	var width := SANS.get_string_size(caption, 0, -1, 13).x + 10
	var box := Rect2(at - Vector2(width / 2, 36), Vector2(width, 19))
	draw_rect(box, INK)
	draw_string(SANS, box.position + Vector2(5, 14), caption, 0, -1, 13, IVORY)


func _chamber(center: Vector2, u: float) -> void:
	draw_rect(Rect2(Vector2.ZERO, size), INK)
	var stone := Color("24313a")
	var rows := ceili(size.y / (54 * u))
	var cols := ceili(size.x / (90 * u))
	for row in rows:
		for col in range(-1, cols):
			var at := Vector2((col + 0.5 * (row % 2)) * 90, row * 54) * u
			var slab := Rect2(at, Vector2(90, 54) * u).grow(-1)
			var light := clampf(1.0 - slab.get_center().distance_to(center) / (460 * u), 0, 1)
			draw_rect(slab, INK.lerp(stone, light + 0.09 * sin(row * 7 + col * 3)))
			draw_line(
				slab.position, slab.position + Vector2.RIGHT * slab.size.x, Color(IVORY, 0.05)
			)
	var brass := Color(GOLD, 0.32)
	for r in [68, 75, 229, 239, 253]:
		draw_arc(center, r * u, 0, TAU, 180, brass, 1, true)
	for i in 96:
		var ray := Vector2.from_angle(i * TAU / 96.0) * u
		draw_line(center + ray * 239, center + ray * (253 if i % 4 == 0 else 244), brass, 1.3, true)
		if i % 24 == 12:
			draw_line(center + ray * 75, center + ray * 229, brass, 1, true)
			_brazier(center + ray * 292, u)


func _glow(at: Vector2, radius: float, color: Color) -> void:
	for i in range(12, 0, -1):
		draw_circle(at, radius * i / 12.0, Color(color, 0.05 * (1.05 - i / 12.0)))


func _brazier(at: Vector2, u: float) -> void:
	_glow(at, 128 * u, Color("f7923d"))
	draw_circle(at, 21 * u, INK)
	draw_circle(at, 16 * u, Color("8e643c"), false, 2, true)
	draw_set_transform(at, 0, Vector2.ONE * u)
	_plate([-12, 3, -11, -14, -4, -9, 4, -28, 12, -6, 8, 5, 0, 8], Color("ff9243"))
	_plate([-7, 3, 0, -12, 6, 2, 0, 7], IVORY)
	draw_set_transform(Vector2.ZERO)
	_glow(at, 40 * u, GOLD)


func _plate(coords: Array, tint: Color) -> void:
	var points := PackedVector2Array()
	for i in range(0, coords.size(), 2):
		points.append(Vector2(coords[i], coords[i + 1]))
	draw_colored_polygon(points, tint)


func _fighter(at: Vector2, u: float, id: String, swinging := false) -> void:
	var hero := id.is_empty()
	var friendly := hero or role(id) == "Ally"
	var tint := JADE if friendly else RED
	var cloak := Color("1c6866") if friendly else Color("912f36")
	var steel := Color("99afa9") if hero else Color("988482")
	var focus := hero or id == _hover
	_glow(at, (91 if focus else 64) * u, tint)
	draw_circle(at, 43 * u, Color(tint, 1.0 if focus else 0.45), false, 2 if focus else 1, true)
	draw_set_transform(at + Vector2.DOWN * 20 * u, 0, Vector2(u, u * 0.34))
	draw_circle(Vector2.ZERO, 34, Color("090d13cf"))
	draw_set_transform(at, 0, Vector2(-u if id in ["D", "C"] else u, u))
	# Mantle, boots, cuirass, shoulder plates.
	_plate([-16, -9, 11, -12, 19, 23, -5, 21, -24, 28], cloak)
	_plate([-15, -7, -4, 2, -20, 25], tint)
	for x in [-11, 6]:
		draw_rect(Rect2(x, 9, 8, 16), INK)
		draw_rect(Rect2(x, 20, 8, 3), steel)
	_plate([-15, -8, 14, -8, 10, 13, 0, 18, -10, 14], INK)
	_plate([-12, -7, 12, -7, 9, 4, 0, 10, -9, 5], steel.darkened(0.4))
	_plate([-11, -4, 0, 0, 10, -4, 0, 6], tint)
	_plate([-21, 4, -19, -8, -9, -11, -11, 0], steel)
	_plate([11, -10, 20, -6, 22, 4, 11, 0], steel)
	draw_line(Vector2(-10, 10), Vector2(10, 9), GOLD, 2)
	# Hood and closed helm.
	_plate([-15, -15, -10, -27, 0, -33, 11, -27, 15, -13, 0, -3], cloak if hero else steel)
	_plate([-12, -17, 0, -24, 12, -17, 8, -7, 0, -4, -9, -8], INK)
	_plate([-14, -18, 0, -26, 13, -18, 0, -21], tint if hero else IVORY)
	draw_line(Vector2(-7, -15), Vector2(7, -15), tint, 2.5)
	if not hero:
		_plate([-2, -23, 2, -23, 1, -6, -1, -6], steel)
		_plate([-4, -31, 2, -38, 9, -36, 3, -31], RED)
	# Blade, guard and shield.
	if not swinging:
		_plate([18, 5, 29, -27, 34, -35, 33, -24, 23, 6], IVORY)
		_plate([21, 6, 34, -35, 33, -24, 23, 6], steel)
		draw_line(Vector2(14, 2), Vector2(29, 8), GOLD, 3)
		draw_circle(Vector2(19, 8), 4, INK)
	_plate([-31, 2, -19, -3, -8, 2, -11, 15, -19, 21, -28, 15], GOLD)
	_plate([-29, 3, -19, -1, -10, 3, -13, 14, -19, 18, -26, 14], cloak)
	_plate([-23, 8, -19, 3, -15, 8, -19, 14], tint)
	draw_set_transform(Vector2.ZERO)


func _fallen(at: Vector2, u: float) -> void:
	draw_set_transform(at, 0, Vector2.ONE * u)
	draw_circle(Vector2.ZERO, 32, Color("100e1590"))
	_plate([-26, 4, -10, -10, 22, 1, 10, 12, -16, 10], Color("602934"))
	_plate([-23, 12, 15, -11, 25, -12, 18, -7], Color("887b70"))
	draw_line(Vector2(-21, 2), Vector2(-12, 17), Color("967348"), 3)
	draw_set_transform(Vector2.ZERO)


func _label(at: Vector2, word: String, tint: Color, letter := false) -> void:
	var font := SERIF if letter else SANS
	var radius := clampf(16 * _unit(), 11, 21)
	var px := roundi(radius * (1.42 if letter else 1.16))
	draw_circle(at, radius + 1, INK if letter else tint, true, -1, true)
	draw_circle(at, radius, Color(tint, 0.55) if letter else INK, false, 1.5, true)
	var baseline := at + Vector2(-radius, px * 0.35)
	draw_string(
		font, baseline, word, HORIZONTAL_ALIGNMENT_CENTER, radius * 2, px, tint if letter else INK
	)


func _aim(center: Vector2, u: float) -> void:
	for id: String in _hp:
		var orders := []
		for i in _marks.size():
			if _marks[i].target == id:
				orders.append(i)
		if orders.is_empty():
			continue
		var ray := center.direction_to(target_center(id))
		var first := center + ray * 50 * u
		var tip := center + ray * 136 * u
		var line := RED if _marks[orders.front()].outside else GOLD
		draw_line(first, tip, Color(line, 0.22), 8, true)
		draw_line(first, tip, line, 2, true)
		for signum in [-1, 1]:
			draw_line(tip, tip - ray.rotated(0.6 * signum) * 11 * u, line, 2, true)
		for j in orders.size():
			var i: int = orders[j]
			var side := (j - (orders.size() - 1) * 0.5) * clampf(36 * u, 25, 46)
			var axis := Vector2.RIGHT if ray.x == 0 else Vector2.DOWN
			var at := first.lerp(tip, 0.48) + axis * side
			_label(at, str(i + 1), RED if _marks[i].outside else GOLD)


func _strike(center: Vector2, u: float, event: Dictionary) -> void:
	var at := target_center(event.target)
	var angle := center.angle_to_point(at)
	var progress := minf(1, inverse_lerp(event.start, event.impact, _tick))
	var after := maxf(0, inverse_lerp(event.impact, event.end, _tick))
	var tint := JADE if _tick < event.impact or _flash.get("outcome") != Practice.HIT else GOLD
	var sweep := angle - 0.95 + pow(progress, 3) * 0.95 + after * 0.9
	var reach := pow(progress, 2) * (1 - after)
	var radius := (75 + reach * 108) * u
	var hand := center + Vector2.from_angle(angle) * (reach * 12 * u)
	_fighter(hand, u * 1.14, "", true)
	draw_set_transform(hand, sweep, Vector2.ONE * u)
	draw_line(Vector2(17, 0), Vector2(45, 0), INK, 7)
	draw_line(Vector2(36, -11), Vector2(36, 11), GOLD, 4)
	_plate([38, -5, 74, -3, 85, 0, 74, 3, 38, 5], IVORY)
	_plate([38, 0, 85, 0, 74, 3, 38, 5], JADE)
	draw_set_transform(Vector2.ZERO)
	for i in 6:
		var fade := (1 - after) * (1 - i / 6.0)
		draw_arc(
			center, radius - i * 3 * u, sweep - 0.75, sweep, 28, Color(tint, fade), 3 * u, true
		)
	draw_line(
		center + Vector2.from_angle(sweep) * 75 * u,
		center + Vector2.from_angle(sweep) * radius,
		Color(IVORY, 1 - after),
		3 * u,
		true
	)
	if _tick < event.impact:
		return
	if _flash.get("impact") != event.impact:
		return
	if _flash.outcome == Practice.HIT:
		for i in 14:
			var ray := Vector2.from_angle(i * TAU / 14.0) * u
			var distance := after * 55 + 8
			draw_line(
				at + ray * distance,
				at + ray * (distance + 25 - i),
				Color(IVORY, 1 - after),
				3 * u,
				true
			)
		draw_circle(at, (24 + after * 60) * u, Color(GOLD, 1 - after), false, 3 * u, true)
	else:
		var word: String = MISS_LABELS[_flash.outcome]
		var pos := at + Vector2(-75, -(42 + after * 15) * u)
		draw_string(SANS, pos, word, HORIZONTAL_ALIGNMENT_CENTER, 150, 18, IVORY)
