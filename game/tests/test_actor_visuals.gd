extends GdUnitTestSuite

# Disposition and height are already replicated but were invisible: a hostile
# square and a friendly one drew identically, and a crouched or airborne one
# was indistinguishable from a standing one. These are the pure functions the
# per-frame redraw reads, so the mapping is asserted without a viewport.

## The operator's bar-geometry-and-colors resolution comment's literal hex
## values, kept apart from `Actor.*_COLOR` so a typo in the production constant
## fails this suite instead of grading itself against its own mistake.
const _HP_BAR_FILL_COLOR := Color("c0392b")
const _HP_BAR_TRACK_COLOR := Color("3a1f1f")
const _WILL_BAR_FILL_COLOR := Color("2e86de")
const _WILL_BAR_TRACK_COLOR := Color("1f2a3a")
const _WILL_BAR_FRIENDLY_COLOR := Color("27ae60")
const _WILL_BAR_HOSTILE_COLOR := Color("c0392b")


func test_hostile_disposition_is_red() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.disposition = -1.0
	assert_str(actor.disposition_kind()).is_equal("hostile")
	assert_that(actor.body_color()).is_equal(Actor.COLOR_HOSTILE)


func test_neutral_disposition_is_grey() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.disposition = 0.0
	assert_str(actor.disposition_kind()).is_equal("neutral")
	assert_that(actor.body_color()).is_equal(Actor.COLOR_NEUTRAL)


func test_friendly_disposition_is_green() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.disposition = 1.0
	assert_str(actor.disposition_kind()).is_equal("friendly")
	assert_that(actor.body_color()).is_equal(Actor.COLOR_FRIENDLY)


## The player is the one square whose colour is an identity, not a reading —
## it has to stay findable on screen no matter what a social verb does to its
## disposition.
func test_player_body_color_is_always_white_regardless_of_disposition() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	player.disposition = -1.0
	assert_that(player.body_color()).is_equal(PlayerActor.COLOR_PLAYER)


func test_airborne_offsets_the_body_up_by_4px() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.height_layer = HeightLayer.AIRBORNE
	assert_float(actor.height_offset()).is_equal_approx(Actor.AIRBORNE_OFFSET_PX, 0.001)
	assert_float(actor.height_fill_multiplier()).is_equal_approx(1.0, 0.001)


func test_crouched_darkens_the_fill() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.height_layer = HeightLayer.CROUCHED
	(
		assert_float(actor.height_fill_multiplier())
		. override_failure_message("a crouched square has to read as lower, not identical")
		. is_less(1.0)
	)
	assert_float(actor.height_offset()).is_equal_approx(0.0, 0.001)


func test_ground_height_is_unmodified() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	actor.height_layer = HeightLayer.GROUND
	assert_float(actor.height_offset()).is_equal_approx(0.0, 0.001)
	assert_float(actor.height_fill_multiplier()).is_equal_approx(1.0, 0.001)


## Every other test in this suite calls body_color()/height_offset()/
## _update_bars() directly, so none of them would catch a broken or unwired
## `_process()` itself — the exact failure mode (visuals silently not applied)
## that shipped past a green suite before this ticket. This drives a real
## engine frame and asserts the Body/StaminaBar nodes actually changed.
func test_process_applies_body_visual_and_bars_on_a_real_frame() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)
	var body: ColorRect = actor.get_node("Body")
	var rest_y := body.position.y

	actor.disposition = -1.0
	actor.height_layer = HeightLayer.AIRBORNE
	actor.stamina_component.spend(30.0)

	await get_tree().process_frame

	(
		assert_that(body.color)
		. override_failure_message("_process never applied body_color() to the Body node")
		. is_equal(actor.body_color())
	)
	(
		assert_float(body.position.y)
		. override_failure_message("_process never applied height_offset() to the Body node")
		. is_equal_approx(rest_y + Actor.AIRBORNE_OFFSET_PX, 0.001)
	)
	var bar: ProgressBar = actor.get_node("StaminaBar")
	(
		assert_float(bar.value)
		. override_failure_message("_process never applied stamina percent to the StaminaBar node")
		. is_equal_approx(actor.stamina_component.percent() / 100.0, 0.001)
	)


func test_process_applies_hp_and_will_bars_on_a_real_frame() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)
	actor.hp = 40.0
	actor.will = 25.0

	await get_tree().process_frame

	(
		assert_float((actor.get_node("HpBar") as ProgressBar).value)
		. override_failure_message("_process never applied hp percent to the HpBar node")
		. is_equal_approx(actor.hp_percent() / 100.0, 0.001)
	)
	(
		assert_float((actor.get_node("WillBar") as ProgressBar).value)
		. override_failure_message("_process never applied will percent to the WillBar node")
		. is_equal_approx(actor.will_percent() / 100.0, 0.001)
	)


## Bottom to top: stamina, will, HP. The pool you spend sits nearest the body;
## the two numbers that decide whether the square is still in the fight sit
## above it. The enemy's telegraph bar keeps its own place under all three.
func test_bar_stack_order_is_hp_above_will_above_stamina() -> void:
	for body: Actor in [TestSupport.make_player(), TestSupport.make_enemy()]:
		var actor: Actor = auto_free(body)
		add_child(actor)
		var hp_y := _bar_top(actor, "HpBar")
		var will_y := _bar_top(actor, "WillBar")
		var stamina_y := _bar_top(actor, "StaminaBar")
		(
			assert_float(hp_y)
			. override_failure_message("%s: HP has to sit above will" % actor.name)
			. is_less(will_y)
		)
		(
			assert_float(will_y)
			. override_failure_message("%s: will has to sit above stamina" % actor.name)
			. is_less(stamina_y)
		)


## Relative ordering alone would still pass a bar shrunk to 2px or a gap closed
## to 1px. `WillBar`/`HpBar` are the two the operator's bar-geometry comment
## binds to a literal 24x3px, 4px-gapped-above-its-neighbor size — `StaminaBar`
## predates this ticket and is not one of them, so only its gap to `WillBar` is
## asserted, not its own size.
func test_will_and_hp_bars_are_24x3px_with_a_4px_gap_above_their_neighbor() -> void:
	for body: Actor in [TestSupport.make_player(), TestSupport.make_enemy()]:
		var actor: Actor = auto_free(body)
		add_child(actor)
		var stamina := actor.get_node("StaminaBar") as Control
		var will := actor.get_node("WillBar") as Control
		var hp := actor.get_node("HpBar") as Control
		_assert_bar_is_24x3(will, actor.name)
		_assert_bar_is_24x3(hp, actor.name)
		(
			assert_float(stamina.offset_top - will.offset_bottom)
			. override_failure_message("%s: will should sit 4px above stamina" % actor.name)
			. is_equal_approx(4.0, 0.001)
		)
		(
			assert_float(will.offset_top - hp.offset_bottom)
			. override_failure_message("%s: hp should sit 4px above will" % actor.name)
			. is_equal_approx(4.0, 0.001)
		)


func _assert_bar_is_24x3(bar: Control, actor_name: String) -> void:
	(
		assert_float(bar.offset_right - bar.offset_left)
		. override_failure_message("%s: %s should be 24px wide" % [actor_name, bar.name])
		. is_equal_approx(24.0, 0.001)
	)
	(
		assert_float(bar.offset_bottom - bar.offset_top)
		. override_failure_message("%s: %s should be 3px tall" % [actor_name, bar.name])
		. is_equal_approx(3.0, 0.001)
	)


func test_bar_base_colors_match_the_spec() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)
	actor.disposition = 0.0

	await get_tree().process_frame

	_assert_color(_fill_color(actor, "HpBar"), _HP_BAR_FILL_COLOR, "HP fill is #C0392B")
	_assert_color(_track_color(actor, "HpBar"), _HP_BAR_TRACK_COLOR, "HP track is #3A1F1F")
	_assert_color(_track_color(actor, "WillBar"), _WILL_BAR_TRACK_COLOR, "will track is #1F2A3A")
	_assert_color(
		_fill_color(actor, "WillBar"),
		_WILL_BAR_FILL_COLOR,
		"a neutral square's will bar is the untinted base blue"
	)


## Disposition already reads as a colour on the body; on the will bar it is the
## same reading again, so a square you have half talked round looks half talked
## round while you are still working on its will.
func test_will_bar_tints_by_disposition_band() -> void:
	var actor: Actor = auto_free(TestSupport.make_enemy())
	add_child(actor)

	actor.disposition = 1.0
	await get_tree().process_frame
	_assert_color(
		_fill_color(actor, "WillBar"),
		_WILL_BAR_FRIENDLY_COLOR,
		"a fully friendly square's will bar reads green"
	)

	actor.disposition = -1.0
	await get_tree().process_frame
	_assert_color(
		_fill_color(actor, "WillBar"),
		_WILL_BAR_HOSTILE_COLOR,
		"a fully hostile square's will bar reads red"
	)


func _bar_top(actor: Actor, bar: String) -> float:
	return (actor.get_node(bar) as Control).position.y


func _fill_color(actor: Actor, bar: String) -> Color:
	return _stylebox_color(actor, bar, "fill")


func _track_color(actor: Actor, bar: String) -> Color:
	return _stylebox_color(actor, bar, "background")


func _stylebox_color(actor: Actor, bar: String, box: String) -> Color:
	var style := (actor.get_node(bar) as ProgressBar).get_theme_stylebox(box) as StyleBoxFlat
	return Color.TRANSPARENT if style == null else style.bg_color


## Component-wise rather than `is_equal`: the will fill is the result of a lerp,
## so an exact-equality assertion would pin float arithmetic rather than colour.
func _assert_color(actual: Color, expected: Color, message: String) -> void:
	assert_float(actual.r).override_failure_message(message).is_equal_approx(expected.r, 0.002)
	assert_float(actual.g).override_failure_message(message).is_equal_approx(expected.g, 0.002)
	assert_float(actual.b).override_failure_message(message).is_equal_approx(expected.b, 0.002)
