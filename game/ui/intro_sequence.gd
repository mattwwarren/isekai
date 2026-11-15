class_name IntroSequence
extends Control

## The opening cards, staged as silent-film intertitles (docs/lore/0001-the-one-truth.md).
##
## Two cards on black, each irised in, held, and irised out. There is no art and
## no audio: v0.1.0 has neither (D-SCOPE), so the card is built to read with
## only type, a vignette, and a reel flicker, and to still read when audio lands.
##
## The clock is advanced by `tick()` rather than by `_process` alone, so a suite
## can play the whole sequence in a few calls instead of waiting out real
## seconds — the same arrangement `Arena.death_deadline_ms` has with the death
## beat. `_process` is a thin wrapper that feeds it the frame delta.
##
## The card is set in the serif (D-CARD), tracked wide: one label carries every
## card, so it is the only surface that uses the serif.

## Fires once, when the last card has finished or the player has skipped past
## it. The origin screen is opened from here, never on a timer of its own.
signal finished

## The Chorus, speaking before anything has happened. Kept verbatim beside the
## lore document that reads them line by line; if these two strings change, that
## document is wrong and not the other way around.
const CARDS := [
	"There is but one truth.\nDeath is infinite and impermanent.",
	"We become one to vanquish evil.\nWhat we do from now on is entirely our own.",
]
const IRIS_IN_S := 0.9
const HOLD_S := 3.2
const IRIS_OUT_S := 0.7
const CARD_S := IRIS_IN_S + HOLD_S + IRIS_OUT_S
## The iris at its widest still leaves a corner vignette: a silent-film frame is
## never a full rectangle of light.
const IRIS_OPEN := 0.78
const IRIS_SHUT := 0.02
const CARD_VARIATION := &"CardLabel"
const GROUND := Color(0.02, 0.02, 0.025, 1.0)
const INK := Color(0.9, 0.88, 0.82, 1.0)
const LINE_SPACING := 14
## How much of the screen's width each side of a card stays black. A line longer
## than what is left wraps: the opening's two cards break their own lines, but a
## taunt is a model-written sentence of up to 400 characters, which one line at
## this size would carry off both edges of the frame.
const TEXT_MARGIN_FRACTION := 0.12
## Reel flicker: a few percent of brightness, irregular, never enough to make a
## line harder to read. Amplitude first, then how often the lamp is re-sampled.
const FLICKER_AMPLITUDE := 0.06
const FLICKER_HZ := 11.0

## What this instance plays. The opening's two cards unless `play_one` swapped
## in a single line: the taunt card (D-TAUNT, RFC 0008 B2) is the world speaking
## too, so it is this node in this register rather than a second one.
var cards: Array = CARDS.duplicate()
var card_index := 0
var elapsed_s := 0.0

var _text: Label = null
var _iris: TextureRect = null
var _ground: ColorRect = null
var _rng := RandomNumberGenerator.new()
var _finished := false


## How far into the current card the sequence has run, as iris radius and ink
## alpha. Static and pure so the curve is assertable without a viewport: the
## suite checks the shape, `_apply` only paints it.
static func stage_for(card_elapsed_s: float) -> Dictionary:
	if card_elapsed_s < IRIS_IN_S:
		var opening := clampf(card_elapsed_s / IRIS_IN_S, 0.0, 1.0)
		return {"iris": lerpf(IRIS_SHUT, IRIS_OPEN, opening), "ink": opening}
	if card_elapsed_s < IRIS_IN_S + HOLD_S:
		return {"iris": IRIS_OPEN, "ink": 1.0}
	var closing := clampf((card_elapsed_s - IRIS_IN_S - HOLD_S) / IRIS_OUT_S, 0.0, 1.0)
	return {"iris": lerpf(IRIS_OPEN, IRIS_SHUT, closing), "ink": 1.0 - closing}


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)


func play() -> void:
	card_index = 0
	elapsed_s = 0.0
	_finished = false
	visible = true
	_rebuild()
	_apply()


## One card, then done: the same iris, hold and flicker as the opening, on a
## line the caller names. The first press ends it, since there is no second card
## to move on to.
func play_one(line: String) -> void:
	cards = [line]
	play()


func is_playing() -> bool:
	return visible and not _finished


## Ends the sequence wherever it is, without emitting a card it never showed.
## Used when the opening is overtaken by something that outranks it.
func skip() -> void:
	if is_playing():
		_finish()


## One card forward. The last card ends the sequence, so two presses clear the
## opening — enough control to move past a thesis on a ninth run, not so little
## that a single stray key eats it.
func advance() -> bool:
	if not is_playing():
		return false
	if card_index + 1 >= cards.size():
		_finish()
		return true
	card_index += 1
	elapsed_s = 0.0
	_apply()
	return true


## Advances the sequence by `delta` seconds, rolling cards as each one's iris
## shuts. Returns whether the sequence is still playing afterward.
func tick(delta: float) -> bool:
	if not is_playing():
		return false
	elapsed_s += maxf(0.0, delta)
	while elapsed_s >= CARD_S:
		if card_index + 1 >= cards.size():
			_finish()
			return false
		elapsed_s -= CARD_S
		card_index += 1
	_apply()
	return true


func _process(delta: float) -> void:
	tick(delta)


func _unhandled_input(input: InputEvent) -> void:
	if not is_playing() or not is_press(input):
		return
	advance()
	get_viewport().set_input_as_handled()


## Any deliberate press moves the card on: a key, a click, or a screen touch.
## An auto-repeat echo is not one, or a held key would eat both cards in a
## frame and the opening would never be seen at all. Public because the account
## screen (`AccountScreen`) is dismissed by the same "any press".
static func is_press(input: InputEvent) -> bool:
	if input is InputEventKey:
		var key := input as InputEventKey
		return key.pressed and not key.is_echo()
	if input is InputEventMouseButton:
		return (input as InputEventMouseButton).pressed
	if input is InputEventScreenTouch:
		return (input as InputEventScreenTouch).pressed
	return false


func _finish() -> void:
	_finished = true
	visible = false
	finished.emit()


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	if _ground != null:
		_ground.size = size
	if _iris != null:
		_iris.size = size
	_fit_text()


func _fit_text() -> void:
	if _text == null:
		return
	var margin := size.x * TEXT_MARGIN_FRACTION
	_text.position = Vector2(margin, 0.0)
	_text.size = Vector2(maxf(0.0, size.x - margin * 2.0), size.y)


func _apply() -> void:
	var stage := stage_for(elapsed_s)
	if _text != null:
		_text.text = String(cards[clampi(card_index, 0, cards.size() - 1)])
		_text.modulate.a = float(stage["ink"]) * _lamp()
	if _iris == null:
		return
	var texture := _iris.texture as GradientTexture2D
	if texture != null:
		# `fill_to` is normalised against the texture, so moving it is the iris
		# opening: the gradient runs clear at the centre to black at that radius.
		texture.fill_to = Vector2(0.5 + float(stage["iris"]), 0.5)


## The projector lamp, sampled on a coarse grid rather than per frame so the
## flicker reads as a reel rather than as noise.
func _lamp() -> float:
	# Seeded off the step rather than advanced per frame: the flicker is
	# texture, not information, and a capture that replays the same card should
	# produce the same frames.
	_rng.seed = int(elapsed_s * FLICKER_HZ) + 1
	return 1.0 - FLICKER_AMPLITUDE * _rng.randf()


func _rebuild() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()

	var ground := ColorRect.new()
	ground.name = "Ground"
	ground.color = GROUND
	ground.size = size
	ground.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(ground)
	_ground = ground

	_text = Label.new()
	_text.name = "Card"
	# The serif and its size come from the theme's card variation, so the size is
	# not repeated here. Tracking is a `FontVariation` over that variation's font,
	# the only Godot 4.7 route to letter spacing.
	_text.theme_type_variation = CARD_VARIATION
	var tracked := FontVariation.new()
	tracked.base_font = ThemeDB.get_project_theme().get_font(&"font", CARD_VARIATION)
	tracked.spacing_glyph = UITokens.CARD_TRACKING_PX
	_text.add_theme_font_override("font", tracked)
	_fit_text()
	_text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_text.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_text.add_theme_constant_override("line_spacing", LINE_SPACING)
	_text.add_theme_color_override("font_color", INK)
	_text.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_text)

	# The iris is a radial gradient rather than a shader: it needs no material,
	# no renderer feature, and no imported asset, and `--write-movie` runs under
	# `gl_compatibility` where the fewer moving parts the better.
	_iris = TextureRect.new()
	_iris.name = "Iris"
	_iris.size = size
	_iris.texture = _make_iris_texture()
	_iris.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_iris)


func _make_iris_texture() -> GradientTexture2D:
	var gradient := Gradient.new()
	gradient.offsets = PackedFloat32Array([0.0, 0.62, 1.0])
	gradient.colors = PackedColorArray(
		[Color(GROUND, 0.0), Color(GROUND, 0.35), Color(GROUND, 1.0)]
	)
	var texture := GradientTexture2D.new()
	texture.gradient = gradient
	texture.fill = GradientTexture2D.FILL_RADIAL
	texture.fill_from = Vector2(0.5, 0.5)
	texture.fill_to = Vector2(0.5 + IRIS_SHUT, 0.5)
	return texture
