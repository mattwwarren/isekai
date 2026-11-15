class_name BodyBar
extends ProgressBar

## The body pool's bar (RFC 0015 B1, proposal D-POOLS). It draws itself from the
## parent actor's `BodyComponent` every frame, so `actor.gd` only gains one
## `@onready` line and its bar-drawing code stays where it is (C1: new logic in a
## new file). Stacked at the top of each actor's bar column, above `HpBar`.
##
## The fill is its own amber (`FILL_COLOR`), distinct from the HP, mana and will
## fills and from every flash colour, so a reader can tell the three apart at a
## glance (pinned by `test_body_bar.gd`).

## Named, not theme-derived: the fill is the one colour in the bar stack nothing
## else owns (RFC 0015 B1, R6).
const FILL_COLOR := Color("d4ac0d")
const TRACK_COLOR := Color("2a2608")

var _track: StyleBoxFlat
var _fill: StyleBoxFlat


func _ready() -> void:
	var actor := get_parent() as Actor
	if actor == null:
		return
	_track = StyleBoxFlat.new()
	_track.bg_color = TRACK_COLOR
	_track.set_border_width_all(int(actor.feedback_params.bar_outline_width_px))
	_track.border_color = actor.feedback_params.bar_outline_color
	add_theme_stylebox_override("background", _track)
	_fill = StyleBoxFlat.new()
	_fill.bg_color = FILL_COLOR
	add_theme_stylebox_override("fill", _fill)


func _process(_delta: float) -> void:
	var actor := get_parent() as Actor
	if actor == null:
		return
	value = actor.body_component.percent() / 100.0
	# The refusal flash lights the track in the body hue while body is the pool that was short
	# (RFC 0018 H4). The fill is already its own colour and never flashes. The flash is
	# presentation: it reads the wall clock only through the hit-feedback component, which
	# already declares itself presentation.
	if actor.hit_feedback_component.is_pool_flashing(BodyComponent.POOL):
		_track.bg_color = actor.hit_feedback_component.mana_bar_flash_color()
	else:
		_track.bg_color = TRACK_COLOR
