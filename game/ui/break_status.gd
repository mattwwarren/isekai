class_name BreakStatus
extends Control

## The one line that says the body is not the player's right now (#863): for a
## D-SOCIAL break the authority drives the body and ignores input, and until
## this line nothing on the player's own screen said so — a hijacked body read as
## a white dot over the bars and, out of combat, as a body that would not move.
##
## Shown for every break state, not only the standing two the badge marks, and
## for exactly as long as `Actor.is_will_broken()` holds: the same run-clock
## comparison `BreakMarker` reads, so the line and the badge end on the same tick.
## What is left is counted in turns on the run clock (D-WALL, D-CLOCK), never in
## ticks or wall seconds, since the clock only moves when a decision commits.
##
## Built in code and attached only to the local player, like `TeachPrompt`, so
## it never rides a remote mirror. The copy lives in `SocialParams`, which the
## telegraph component in `actors/` shares.

## Clears `TeachPrompt`'s line (y=20, 24 px high) when the turn strip is hidden.
const TOP_PX := 52.0
## The gap kept under the turn strip's panel while the strip shows.
const STRIP_GAP_PX := 8.0
const LABEL_HEIGHT_PX := 24.0
const STATUS_MARGIN_PX := 20.0
## Kept as a name: `BattleInfusionButtons` reads it for the infusion hint. The
## value is `UITokens.CAUTION`, the orange this line has always drawn.
const STATUS_COLOR := UITokens.CAUTION

var player: PlayerActor = null
## The strip this line sits below while it shows. Its panel grows with its rows,
## so the line re-reads where it ends every frame rather than once.
var turn_strip: TurnStrip = null

var _label: Label = null


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build()
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)


func _process(_delta: float) -> void:
	_place()
	if player == null or not player.is_will_broken():
		visible = false
		return
	_label.text = status_text(player)
	visible = true


func prompt_text() -> String:
	return "" if _label == null else _label.text


## "Not your move: <cause> — <state phrase> — <turns>", read off the body's own
## replicated break fields and the run clock it shares with every peer.
static func status_text(actor: Actor) -> String:
	var turns := SocialParams.turns_left(
		actor.will_break_until_ms, Arena.now_tick_of(actor), TimelineClock.interval(actor)
	)
	return (
		"Not your move: %s — %s — %s"
		% [
			SocialParams.cause_phrase(actor.will_break_cause, actor.last_social_verb),
			SocialParams.state_phrase(actor.will_break_state),
			"1 turn left" if turns == 1 else "%d turns left" % turns,
		]
	)


## At `TOP_PX`, or `STRIP_GAP_PX` under the turn strip's panel while that shows,
## whichever is lower on screen.
func _place() -> void:
	if _label == null:
		return
	var top := TOP_PX
	if turn_strip != null:
		top = maxf(TOP_PX, turn_strip.panel_bottom_px() + STRIP_GAP_PX)
	_label.position.y = top


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	if _label != null:
		_label.position.x = STATUS_MARGIN_PX
		_label.size = Vector2(size.x - STATUS_MARGIN_PX * 2.0, LABEL_HEIGHT_PX)
		_place()


func _build() -> void:
	_label = Label.new()
	_label.name = "Status"
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.add_theme_font_size_override("font_size", UITokens.FONT_LABEL)
	_label.add_theme_color_override("font_color", STATUS_COLOR)
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	add_child(_label)
