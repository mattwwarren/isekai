extends GdUnitTestSuite

# RFC 0018 H1 (#1082): the arithmetic and copy behind the player's pool panel.
# The static helpers are pure; the one test that reads a body needs a real
# PlayerActor in an arena, so the pool fields are the replicated ones and not a
# stub. No test here hits a model (D-LLM).

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena._floor_loaded = true
	TestSupport.set_tick(_arena, 0)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)


# --- Integers -----------------------------------------------------------------


func test_integers_never_lie_about_a_living_pool() -> void:
	assert_str(PoolReadout.value_text(0.4, 100.0)).is_equal("1/100")
	assert_str(PoolReadout.value_text(99.6, 100.0)).is_equal("99/100")
	assert_str(PoolReadout.value_text(64.0, 100.0)).is_equal("64/100")
	assert_str(PoolReadout.value_text(0.0, 100.0)).is_equal("0/100")
	(
		assert_str(PoolReadout.value_text(-0.4, 100.0))
		. override_failure_message("a body just under zero must not read as 0")
		. is_equal("-1/100")
	)


func test_the_maximum_is_rounded_to_a_whole_number() -> void:
	assert_str(PoolReadout.value_text(10.0, 149.6)).is_equal("10/150")


# --- Deficit ------------------------------------------------------------------


func test_deficit_is_a_whole_number_below_zero_and_zero_otherwise() -> void:
	assert_int(PoolReadout.deficit_of(-30.0, 100.0)).is_equal(30)
	assert_int(PoolReadout.deficit_of(-0.4, 100.0)).is_equal(1)
	assert_int(PoolReadout.deficit_of(0.0, 100.0)).is_equal(0)
	assert_int(PoolReadout.deficit_of(5.0, 100.0)).is_equal(0)


func test_deficit_is_capped_at_one_full_pool() -> void:
	# D-RED: the floor is one full pool below zero (PoolArithmetic).
	assert_int(PoolReadout.deficit_of(-250.0, 100.0)).is_equal(100)


# --- The red line -------------------------------------------------------------


func test_red_line_copy_is_exact() -> void:
	# Restated here, as test_break_status.gd does, so a reworded line fails this
	# suite instead of grading itself against its own mistake.
	assert_str(PoolReadout.red_line("Mana", 30)).is_equal(
		"Mana is in the red: 30 below empty. Verbs can fail."
	)
	assert_str(PoolReadout.red_line("Body", 5)).is_equal(
		"Body is in the red: 5 below empty. Verbs can fail."
	)


func test_red_line_is_empty_without_a_deficit() -> void:
	assert_str(PoolReadout.red_line("Mana", 0)).is_empty()


func test_only_mana_and_body_can_be_in_the_red() -> void:
	assert_bool(PoolReadout.is_red_pool(&"mana")).is_true()
	assert_bool(PoolReadout.is_red_pool(&"body")).is_true()
	assert_bool(PoolReadout.is_red_pool(&"hp")).is_false()
	assert_bool(PoolReadout.is_red_pool(&"will")).is_false()


# --- Pools, labels and hues ---------------------------------------------------


func test_pool_order_and_labels() -> void:
	assert_array(PoolReadout.POOLS).is_equal([&"hp", &"will", &"mana", &"body"])
	assert_str(PoolReadout.LABELS[&"hp"]).is_equal("HP")
	assert_str(PoolReadout.LABELS[&"will"]).is_equal("Will")
	assert_str(PoolReadout.LABELS[&"mana"]).is_equal("Mana")
	assert_str(PoolReadout.LABELS[&"body"]).is_equal("Body")


func test_each_pool_has_its_own_hue_and_track() -> void:
	assert_bool(PoolReadout.hue(&"hp").is_equal_approx(UITokens.POOL_HP)).is_true()
	assert_bool(PoolReadout.hue(&"will").is_equal_approx(UITokens.POOL_WILL)).is_true()
	assert_bool(PoolReadout.hue(&"mana").is_equal_approx(UITokens.POOL_MANA)).is_true()
	assert_bool(PoolReadout.hue(&"body").is_equal_approx(UITokens.POOL_BODY)).is_true()
	assert_bool(PoolReadout.track(&"hp").is_equal_approx(UITokens.POOL_HP_TRACK)).is_true()
	assert_bool(PoolReadout.track(&"will").is_equal_approx(UITokens.POOL_WILL_TRACK)).is_true()
	assert_bool(PoolReadout.track(&"mana").is_equal_approx(UITokens.POOL_MANA_TRACK)).is_true()
	assert_bool(PoolReadout.track(&"body").is_equal_approx(UITokens.POOL_BODY_TRACK)).is_true()


func test_the_four_hues_are_distinct_and_read_on_the_panel() -> void:
	var hues: Array[Color] = []
	for id: StringName in PoolReadout.POOLS:
		hues.append(PoolReadout.hue(id))
		var contrast := _contrast(PoolReadout.hue(id), UITokens.GROUND_PANEL)
		(
			assert_bool(contrast >= UITokens.MIN_POOL_CONTRAST)
			. override_failure_message("%s hue %.2f:1 below floor" % [id, contrast])
			. is_true()
		)
	for i in hues.size():
		for j in range(i + 1, hues.size()):
			assert_bool(hues[i].is_equal_approx(hues[j])).is_false()


# --- Reading the real fields ---------------------------------------------------


func test_entries_read_the_real_fields() -> void:
	# Pools are set on a body that is in the tree: mana_component and
	# body_component are @onready, and reset() has run only once the body entered.
	_player.hp = 64.0
	_player.hp_max = 120.0
	_player.will = 30.0
	_player.will_max = 80.0
	_player.mana_component.spend(130.0)
	_player.body_component.spend(10.0)

	var rows := PoolReadout.entries(_player)
	assert_int(rows.size()).is_equal(4)
	var by_id := {}
	for row: Dictionary in rows:
		by_id[row["id"]] = row

	assert_float(by_id[&"hp"]["current"]).is_equal_approx(64.0, 0.001)
	assert_float(by_id[&"hp"]["maximum"]).is_equal_approx(120.0, 0.001)
	assert_float(by_id[&"will"]["current"]).is_equal_approx(30.0, 0.001)
	assert_float(by_id[&"will"]["maximum"]).is_equal_approx(80.0, 0.001)
	(
		assert_float(by_id[&"mana"]["current"])
		. override_failure_message("mana should end in the red at -30")
		. is_equal_approx(-30.0, 0.001)
	)
	assert_float(by_id[&"mana"]["maximum"]).is_equal_approx(
		_player.mana_component.mana_params.max_mana, 0.001
	)
	assert_int(by_id[&"mana"]["deficit"]).is_equal(30)
	assert_float(by_id[&"body"]["current"]).is_equal_approx(
		_player.body_component.body_params.max_body - 10.0, 0.001
	)
	assert_float(by_id[&"body"]["maximum"]).is_equal_approx(
		_player.body_component.body_params.max_body, 0.001
	)
	assert_int(by_id[&"body"]["deficit"]).is_equal(0)


func test_hp_and_will_at_zero_show_no_red_line() -> void:
	_player.hp = 0.0
	_player.will = 0.0
	for row: Dictionary in PoolReadout.entries(_player):
		if row["id"] == &"hp" or row["id"] == &"will":
			assert_int(row["deficit"]).is_equal(0)


# --- Helpers ------------------------------------------------------------------


## WCAG 2.x contrast ratio between two opaque colours.
func _contrast(a: Color, b: Color) -> float:
	var la := _luminance(a)
	var lb := _luminance(b)
	return (maxf(la, lb) + 0.05) / (minf(la, lb) + 0.05)


func _luminance(c: Color) -> float:
	return 0.2126 * _linear(c.r) + 0.7152 * _linear(c.g) + 0.0722 * _linear(c.b)


func _linear(channel: float) -> float:
	return channel / 12.92 if channel <= 0.03928 else pow((channel + 0.055) / 1.055, 2.4)
