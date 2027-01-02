extends Control

const SERIF := preload("res://assets/fonts/SourceSerif4-Regular.ttf")
const SANS := preload("res://assets/fonts/Inter-Regular.ttf")
const GOLD := Color("e9bc72")
const LIGHT := Color("f6eddc")
const MUTED := Color("a1b0b5")
const TEAL := Color("79dacc")
const LINE := Color("34424a")
const RED := Color("fc9180")
const OUTCOMES := {Practice.HIT: "hit", Practice.EMPTY: "miss", Practice.SHORTFALL: "tired"}

var state: Dictionary
var arena := PracticeArena.new()
var editor := PracticeEditor.new()
var playing := false
var playback_rate := 1.0
var _sim: PracticeResolver
var _specialist := false
var _wave := true
var _view := {}
var _log := RichTextLabel.new()
var _groups := {}
var _living := 0
var _marks: Array = []
var _seen: Array = []
var _next: Dictionary
var _status := ""
var _body := 0.0
var _compact := false
var _cleared := false


func _ready() -> void:
	if not offline_args(OS.get_cmdline_args() + OS.get_cmdline_user_args()):
		printerr("Practice is offline. Network and Oracle options are unavailable.")
		get_tree().quit(2)
		return
	get_window().min_size = Vector2i(844, 390)
	add_child(arena)
	add_child(editor)
	add_child(_log)
	_log.add_theme_font_override("normal_font", SANS)
	_log.add_theme_font_size_override("normal_font_size", 13)
	_log.add_theme_color_override("default_color", MUTED)
	var panel := StyleBoxFlat.new()
	panel.bg_color = Color("0d151ef2")
	panel.set_content_margin_all(4)
	_log.add_theme_stylebox_override("normal", panel)
	_log.scroll_following = true
	_log.focus_mode = FOCUS_NONE
	arena.picked.connect(editor.select_target)
	arena.landed.connect(_landed)
	arena.finished.connect(_finish)
	editor.changed.connect(_preview)
	editor.committed.connect(_commit)
	editor.retried.connect(_retry)
	editor.profile_changed.connect(_start)
	editor.arrangement_changed.connect(_arrange)
	resized.connect(_layout)
	_layout()
	_start(false)


static func offline_args(args: PackedStringArray) -> bool:
	for arg in args:
		var key := arg.get_slice("=", 0).to_lower()
		if (
			key.begins_with("--oracle")
			or key in ["--server", "--connect", "--host", "--port", "--listen", "--join"]
		):
			return false
	return true


func _layout() -> void:
	_compact = size.y < 620 or size.x < 1000
	var pad := 8.0 if _compact else 20.0
	var top := 39.0 if _compact else 74.0
	var bottom := 6.0 if _compact else 46.0
	var width := 310.0 if _compact else clampf(size.x * 0.29, 350.0, 420.0)
	editor.position = Vector2(size.x - width - pad, top)
	editor.size = Vector2(width, size.y - top - bottom)
	arena.position = Vector2(pad, top)
	arena.size = Vector2(editor.position.x - 3 * pad, editor.size.y - (55 if _compact else 94))
	_log.position = arena.position + Vector2(6, arena.size.y - PracticeArena.LOG_HEIGHT)
	_log.size = Vector2(arena.size.x - 12, PracticeArena.LOG_HEIGHT)
	queue_redraw()


func _arrange(wave: bool) -> void:
	if not playing:
		_wave = wave
		_retry()


func _retry() -> void:
	_start(_specialist)


func _start(specialist: bool) -> void:
	if playing:
		return
	_specialist = specialist
	var revision := int(state.get("revision", 0)) + 1
	var initial := (
		Practice.wave(specialist, revision) if _wave else Practice.snapshot(specialist, revision)
	)
	_sim = PracticeResolver.new(initial)
	state = _sim.snapshot()
	_living = state.hp.size()
	_log.visible = false
	_log.text = ""
	_groups.clear()
	_body = state.body
	_cleared = false
	_marks = []
	_seen = []
	_status = "Choose grunts in order"
	arena.reset(state)
	editor.reset(specialist, _wave)
	_preview([])
	queue_redraw()


func _preview(targets: Array) -> void:
	if playing or _cleared:
		return
	_view = _sim.preview(state, Practice.chart(state, targets))
	_marks = _view.marks
	_seen = []
	_status = "Choose grunts in order" if targets.is_empty() else "Planned strikes"
	if _wave:
		_status = "Plan actions" if targets.is_empty() else "Planned actions"
		_log.visible = false
	editor.show_preview(_view)
	arena.show_marks(_bars())
	queue_redraw()


func _bars() -> Array:
	return _marks if _view.carry.is_empty() else [_view.carry] + _marks


func _commit(targets: Array) -> void:
	if playing or _cleared:
		return
	var result := _sim.resolve(state, Practice.chart(state, targets))
	if not result.valid:
		_preview(targets)
		return
	playing = true
	editor.set_locked(true)
	_next = result.state
	_seen = []
	_groups.clear()
	_log.text = ""
	if not _wave:
		_marks = result.trace
	_status = "Committed"
	arena.play(result.trace, state.tick, _next.tick, playback_rate)
	queue_redraw()


func _landed(event: Dictionary) -> void:
	_seen.append(event)
	if _wave:
		_record(event)
	_body = event.body
	_status = "Resolving"
	queue_redraw()


func _record(event: Dictionary) -> void:
	if event.phase == "start":
		return
	var label: String = event.outcome
	var who: String = event.actor
	if event.phase == "impact":
		label = OUTCOMES[event.outcome]
		who = event.target
		if event.outcome == Practice.HIT and event.hp <= 0:
			_living -= 1
	if event.reason:
		label += " (%s)" % event.reason
	var group := "%d  %s" % [event.tick, label]
	if not _groups.has(group):
		_groups[group] = []
	_groups[group].append(who)
	var lines := PackedStringArray()
	for key: String in _groups:
		lines.append("%s  %s" % [key, ", ".join(_groups[key])])
	_log.visible = true
	_log.text = "Observed    " + "     •     ".join(lines)


func _finish() -> void:
	state = _next
	_body = state.body
	_cleared = state.hp.values().max() <= 0.0
	if _wave:
		_view = _sim.preview(state, Practice.chart(state, []))
		_marks = []
		arena.show_marks(_bars())
	editor.finish(_cleared)
	playing = false
	_status = "Room clear" if _cleared else "Next window"
	queue_redraw()


func _process(_delta: float) -> void:
	if playing:
		queue_redraw()


func _draw() -> void:
	if state.is_empty():
		return
	draw_rect(Rect2(Vector2.ZERO, size), Color("0b1117"))
	var left := arena.position.x
	var y := 26.0 if _compact else 46.0
	var x := left + (134 if _compact else 206)
	draw_string(SERIF, Vector2(left, y), "The Descent", 0, -1, 21 if _compact else 33, LIGHT)
	draw_string(SANS, Vector2(x, y - 1), "◆   PRACTICE", 0, -1, 12 if _compact else 14, GOLD)
	if _wave:
		var reminder := "Long wave  ·  %d/9 alive  ·  Grunts can’t attack or react" % _living
		draw_string(SANS, Vector2(x + 112, y - 1), reminder, 0, -1, 12 if _compact else 15, LIGHT)
	else:
		draw_string(
			SANS,
			Vector2(x + 112, y - 1),
			"Stationary four  ·  Grunts can’t attack or react",
			0,
			-1,
			12 if _compact else 15,
			LIGHT
		)
	var stats := (
		"Window %02d      •      Body %d / %d"
		% [state.window if _cleared else state.window + 1, floori(_body), Practice.BODY.max_body]
	)
	draw_string(
		SANS,
		Vector2(size.x - left - SANS.get_string_size(stats, 0, -1, 15).x, y),
		stats,
		0,
		-1,
		15,
		TEAL
	)
	_draw_timeline()
	if not _compact:
		var hints := (
			"Left click   Add strike        Right click   Quick strike        "
			+ "Backspace   Undo        Enter   Commit        R   Retry"
		)
		draw_string(SANS, Vector2(left, size.y - 17), hints, 0, -1, 14, MUTED)


func _draw_timeline() -> void:
	var x := arena.position.x
	var w := arena.size.x
	var y := arena.position.y + arena.size.y + (19 if _compact else 32)
	var font_size := 13 if _compact else 16
	var ink := TEAL if _cleared else LIGHT
	draw_string(SANS, Vector2(x, y), _status, 0, -1, font_size, ink)
	if _wave:
		_wave_timeline(x, w, y, font_size)
		return
	var summary := ""
	for hit: Dictionary in _seen:
		var label: String = OUTCOMES[hit.outcome]
		summary += "    %s %s" % [hit.target, label]
	draw_string(SANS, Vector2(x, y), summary, HORIZONTAL_ALIGNMENT_RIGHT, w, font_size, MUTED)
	y += 19 if _compact else 32
	draw_rect(Rect2(x, y - 2, w, 4), LINE)
	var base := int(state.tick) - (Practice.WINDOW if not playing and not _seen.is_empty() else 0)
	var scale_x := w / Practice.WINDOW
	for i in _marks.size():
		var mark: Dictionary = _marks[i]
		if mark.get("outside", false):
			continue
		var start := x + (int(mark.start) - base) * scale_x
		var impact := x + (int(mark.impact) - base) * scale_x
		var end := x + (int(mark.end) - base) * scale_x
		var color := GOLD
		if i < _seen.size():
			color = TEAL if _seen[i].outcome == Practice.HIT else RED
		draw_rect(Rect2(start + 1, y - 4, impact - start - 1, 8), color.darkened(0.25))
		draw_rect(Rect2(impact, y - 4, end - impact - 2, 8), color.darkened(0.64))
		draw_circle(Vector2(impact, y), font_size, color, true, -1, true)
		draw_string(
			SANS,
			Vector2(impact - font_size, y + 5),
			mark.target,
			HORIZONTAL_ALIGNMENT_CENTER,
			2 * font_size,
			font_size,
			Color("111920")
		)
	if playing:
		var pos := x + (arena.elapsed_tick() - base) * scale_x
		draw_line(Vector2(pos, y - 16), Vector2(pos, y + 16), LIGHT, 2)


func _wave_timeline(x: float, w: float, y: float, px: int) -> void:
	var summary := "Est. exposure %d ticks   ·   Ready %d" % [_view.exposure, _view.ready]
	if not _view.carry.is_empty():
		summary = "Locked to %d   ·   " % _view.carry.end + summary
	if _view.ready > state.tick + Practice.WINDOW:
		summary += "  (carry)"
	var available := w - SANS.get_string_size(_status, 0, -1, px).x - 10
	var font_size := px
	while font_size > 10 and SANS.get_string_size(summary, 0, -1, font_size).x > available:
		font_size -= 1
	draw_string(SANS, Vector2(x, y), summary, HORIZONTAL_ALIGNMENT_RIGHT, w, font_size, TEAL)
	y += 19 if _compact else 32
	var scale_x := w / Practice.WINDOW
	draw_rect(Rect2(x, y - 2, w, 4), LINE)
	var bars := _bars()
	for i in bars.size():
		var mark: Dictionary = bars[i]
		if mark.get("outside", false):
			continue
		var locked: bool = mark.start < state.tick
		var first := x + maxi(0, mark.start - state.tick) * scale_x
		var last := x + mini(Practice.WINDOW, mark.end - state.tick) * scale_x
		var color := MUTED if locked else (GOLD if mark.kind == "strike" else TEAL)
		draw_rect(Rect2(first, y - 5, maxf(0, last - first - 2), 10), color.darkened(0.45))
		var text: String = Practice.DIRECTIONS[mark.direction] if mark.kind == "step" else "Wait"
		var at := (first + last) * 0.5
		if mark.kind == "strike":
			if mark.impact < state.tick or mark.impact > state.tick + Practice.WINDOW:
				continue
			at = x + (mark.impact - state.tick) * scale_x
			var number := i + 1 if _view.carry.is_empty() else i
			text = ("•" if locked else str(number)) + mark.target
			draw_circle(Vector2(at, y), 5, color)
		var width := SANS.get_string_size(text, 0, -1, px).x + 6
		at = clampf(at, x + width / 2, x + w - width / 2)
		draw_rect(Rect2(at - width / 2, y - px, width, 2 * px), color)
		draw_string(
			SANS,
			Vector2(at - width / 2, y + px * 0.36),
			text,
			HORIZONTAL_ALIGNMENT_CENTER,
			width,
			px,
			Color("10171e")
		)
	if playing:
		var pos := x + minf(w, (arena.elapsed_tick() - state.tick) * scale_x)
		draw_line(Vector2(pos, y - 16), Vector2(pos, y + 16), LIGHT, 2)
