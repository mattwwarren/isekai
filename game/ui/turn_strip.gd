class_name TurnStrip
extends Control

## The turn strip (D-GROUP): what is due this beat, a horde read as one row with
## a count — "×12 Husks" rather than twelve names. A screen element beside the
## battle panel, visibly UI rather than a card (D-CARD).
##
## Built in code and attached only to the local player, like `BattleActionMenu`.
## It reads `TurnBasedCombat.pending_strip_entries` and nothing else, so it can
## show no HP, will, speed or tick, and it never touches the network or a model.

const PANEL_MARGIN_PX := 20.0
const PANEL_COLOR := Color(0.06, 0.07, 0.1, 0.88)
const ROW_COLOR := Color(0.9, 0.78, 0.62, 1.0)
const ROW_FONT_SIZE := 14
## A hostile with no floor-document kind (a miniboss event carries none). Never
## "NPC", which names non-hostile personas.
const UNNAMED_HOSTILE := "Hostile"

var arena: Arena = null
var player: PlayerActor = null

var _panel: PanelContainer = null
var _rows: VBoxContainer = null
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
	var active := arena != null and player != null and arena.turn_controller.is_combat_for(player)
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
	if texts == rows():
		return
	for child in _rows.get_children():
		_rows.remove_child(child)
		child.queue_free()
	for text: String in texts:
		_rows.add_child(_row(text))
	_panel.visible = not texts.is_empty()
	_panel.reset_size()
	_fit_viewport()


## The rows as shown, top to bottom.
func rows() -> Array[String]:
	var texts: Array[String] = []
	if _rows == null:
		return texts
	for child in _rows.get_children():
		texts.append((child as Label).text)
	return texts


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
	if _panel != null:
		_panel.position = Vector2(
			maxf(PANEL_MARGIN_PX, (size.x - _panel.size.x) * 0.5), PANEL_MARGIN_PX
		)


func _build() -> void:
	_panel = PanelContainer.new()
	_panel.name = "Panel"
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = PANEL_COLOR
	style.set_content_margin_all(10.0)
	_panel.add_theme_stylebox_override("panel", style)
	_panel.visible = false
	add_child(_panel)

	_rows = VBoxContainer.new()
	_rows.name = "Rows"
	_rows.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_child(_rows)


func _row(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", ROW_FONT_SIZE)
	label.add_theme_color_override("font_color", ROW_COLOR)
	return label
