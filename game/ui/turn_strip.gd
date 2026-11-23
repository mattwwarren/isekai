class_name TurnStrip
extends Control

## The turn strip (D-GROUP): what is due this beat, a horde read as one row with
## a count — "×12 Husks" rather than twelve names. A screen element beside the
## battle panel, visibly UI rather than a card (D-CARD).
##
## Built in code and attached only to the local player, like `BattleActionMenu`.
## Its rows come from `TurnBasedCombat.pending_strip_entries`; its away line
## from the replicated `turn_idle_protected` flag of the party's bodies, as a
## count or a fixed phrase (D-ORDER, #635). So it can show no HP, will, speed or
## tick, and it never touches the network or a model.

const PANEL_MARGIN_PX := 20.0
## The protected player's own away line; everyone else sees a count.
const AWAY_SELF_TEXT := "Away — act to rejoin"
## The same line for a body protected while it owes a level-up pick (#672).
const CHOOSING_SELF_TEXT := "Choosing — the party goes on"
## A hostile with no floor-document kind (a miniboss event carries none). Never
## "NPC", which names non-hostile personas.
const UNNAMED_HOSTILE := "Hostile"

var arena: Arena = null
var player: PlayerActor = null

var _panel: PanelContainer = null
var _style: StyleBoxFlat = null
var _stack: VBoxContainer = null
var _rows: VBoxContainer = null
var _away: Label = null
## The phone top-row placement (#1192): when non-empty, the strip is one line in this rect (the
## band, right of the body-state slot) instead of a stack at the top centre.
var _band_rect := Rect2()
var _playback_duration_ms := 0
var _playback_elapsed_ms := 0.0


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build()
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)
	if arena != null:
		arena.turn_controller.beat_playback_started.connect(_on_beat_playback_started)


func _process(_delta: float) -> void:
	var active := is_active(arena, player)
	visible = active
	if active:
		_playback_elapsed_ms = minf(_playback_duration_ms, _playback_elapsed_ms + _delta * 1000.0)
		if _panel != null and _playback_duration_ms > 0:
			var progress := _playback_elapsed_ms / float(_playback_duration_ms)
			_panel.modulate.a = lerpf(0.65, 1.0, progress)
		refresh()


## Starts the local row playback fade for the beat that just played. Resolution
## has already completed; this is deliberately local UI playback, not a second
## authority clock.
func _on_beat_playback_started(duration_ms: int, _turn_number: int) -> void:
	_playback_duration_ms = maxi(0, duration_ms)
	_playback_elapsed_ms = 0.0
	if _panel != null:
		_panel.modulate.a = 0.65


## Whether the strip is drawn at all for `player` in `arena`: in a turn-based fight for it, or while
## its body is protected. One rule for the strip and for whatever shares its screen row.
static func is_active(arena_now: Arena, player_now: PlayerActor) -> bool:
	return (
		arena_now != null
		and player_now != null
		and (arena_now.turn_controller.is_combat_for(player_now) or player_now.turn_idle_protected)
	)


func playback_duration_ms() -> int:
	return _playback_duration_ms


func playback_elapsed_ms() -> float:
	return _playback_elapsed_ms


func refresh() -> void:
	if _rows == null or arena == null or player == null:
		return
	var texts: Array[String] = []
	for entry: Dictionary in arena.turn_controller.pending_strip_entries(player):
		var count := int(entry[TurnBasedCombat.STRIP_COUNT_KEY])
		texts.append(
			"×%d %s" % [count, _register(str(entry[TurnBasedCombat.STRIP_ARCHETYPE_KEY]), count)]
		)
	var away := away_text()
	var lines: Array[String] = texts
	if _band_rect.size.x > 0.0:
		# One line in the band: the rows and the away line joined, so nothing stacks down into
		# the top row or the controls under it.
		var joined := _band_line(texts, away)
		lines.clear()
		if not joined.is_empty():
			lines.append(joined)
		away = ""
	if lines == rows() and away == _away.text:
		return
	if lines != rows():
		for child in _rows.get_children():
			_rows.remove_child(child)
			child.queue_free()
		for text: String in lines:
			_rows.add_child(_row(text))
	_away.text = away
	_away.visible = not away.is_empty()
	_panel.visible = not lines.is_empty() or not away.is_empty()
	_panel.reset_size()
	_fit_viewport()


## Places the strip in `rect` (viewport pixels) as one line, the top-row band's turn slot, which
## `TouchTopRow` keeps clear of the status line and the pool row. The slot is the panel's fixed
## size and a longer line is clipped with an ellipsis. An empty rect returns the strip to the
## top-centre stack.
func set_band(rect: Rect2) -> void:
	if rect == _band_rect:
		return
	_band_rect = rect
	if _style != null:
		var pad := float(UITokens.SPACE_1) if rect.size.x > 0.0 else 10.0
		_style.set_content_margin_all(pad)
	if _panel != null:
		_panel.custom_minimum_size = rect.size
		_panel.reset_size()
	if _rows != null:
		for child in _rows.get_children():
			_clip(child as Label)
	_fit_viewport()
	refresh()


## The band's one line: the rows joined with a dot, then the away line; empty when there is none.
static func _band_line(texts: Array[String], away: String) -> String:
	var parts: Array[String] = []
	parts.append_array(texts)
	if not away.is_empty():
		parts.append(away)
	var joined := ""
	for index: int in parts.size():
		joined += ("" if index == 0 else "  ·  ") + parts[index]
	return joined


## The rows as shown, top to bottom.
func rows() -> Array[String]:
	var texts: Array[String] = []
	if _rows == null:
		return texts
	for child in _rows.get_children():
		texts.append((child as Label).text)
	return texts


## The away line under the rows: on the protected player's own strip,
## `CHOOSING_SELF_TEXT` while it owes a pick and `AWAY_SELF_TEXT` otherwise; on
## every other strip "×N away" for the protected bodies, otherwise empty.
func away_text() -> String:
	if arena == null or player == null:
		return ""
	if player.turn_idle_protected:
		if arena.run_level_up.has_pending(player):
			return CHOOSING_SELF_TEXT
		return AWAY_SELF_TEXT
	var away := 0
	for child in arena.actors.get_children():
		if child is PlayerActor and child != player and (child as PlayerActor).turn_idle_protected:
			away += 1
	return "×%d away" % away if away > 0 else ""


## Where the strip's panel ends on screen, or 0.0 while it is not drawn: the one
## layout fact a sibling surface at the top of the screen (`BreakStatus`) places
## itself against, so the panel itself stays private to this class.
func panel_bottom_px() -> float:
	if not visible or _panel == null or not _panel.visible:
		return 0.0
	return _panel.position.y + _panel.size.y


## "husk" -> "Husk", the same register `VerbTelegraphComponent._who` names a lone
## hostile in, plural once there is more than one.
static func _register(archetype: String, count: int) -> String:
	var kind := VerbTelegraphComponent.archetype_display_name(archetype)
	if kind.is_empty():
		kind = UNNAMED_HOSTILE
	return kind + "s" if count > 1 else kind


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	if _panel != null and _band_rect.size.x > 0.0:
		_panel.position = _band_rect.position
	elif _panel != null:
		_panel.position = Vector2(
			maxf(PANEL_MARGIN_PX, (size.x - _panel.size.x) * 0.5), PANEL_MARGIN_PX
		)


## The panel's rect in viewport pixels while it is drawn, else an empty rect. A test reads it
## to place the strip against the top row.
func panel_rect() -> Rect2:
	if not visible or _panel == null or not _panel.visible:
		return Rect2()
	return Rect2(_panel.position, _panel.size)


func _build() -> void:
	_panel = PanelContainer.new()
	_panel.name = "Panel"
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_style = StyleBoxFlat.new()
	_style.bg_color = UITokens.GROUND_OVERLAY
	_style.set_content_margin_all(10.0)
	_panel.add_theme_stylebox_override("panel", _style)
	_panel.visible = false
	add_child(_panel)

	_stack = VBoxContainer.new()
	_stack.name = "Stack"
	_stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_child(_stack)

	_rows = VBoxContainer.new()
	_rows.name = "Rows"
	_rows.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_stack.add_child(_rows)

	_away = _row("")
	_away.name = "Away"
	_away.add_theme_color_override("font_color", UITokens.INK_MUTED)
	_away.visible = false
	_stack.add_child(_away)


## In the band the line is a caption clipped to the slot's width with an ellipsis, never grown
## past it.
func _clip(label: Label) -> void:
	var in_band := _band_rect.size.x > 0.0
	label.clip_text = in_band
	label.text_overrun_behavior = (
		TextServer.OVERRUN_TRIM_ELLIPSIS if in_band else TextServer.OVERRUN_NO_TRIMMING
	)
	# The band's slot is narrow: the line is a caption there, so a horde's count still fits.
	label.add_theme_font_size_override(
		"font_size", UITokens.FONT_CAPTION if in_band else UITokens.FONT_BODY
	)


func _row(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_clip(label)
	label.add_theme_color_override("font_color", UITokens.INK)
	return label
