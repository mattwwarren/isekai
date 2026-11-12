extends GdUnitTestSuite

# The refresh frame's `body_max_bonus` reaches the body pool (RFC 0015 B1,
# D-GROWPOOL, B1 scope). Separate from `test_player_vitals.gd` so that suite does
# not grow. The wire field is read through `ContractLinkChecks`, never a literal
# (C2, enforced by `test_link_field_literals.gd`).


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_a_body_bonus_raises_the_body_maximum() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 20.0))
	assert_float(player.body_component.body_params.max_body).is_equal_approx(170.0, 0.001)


func test_the_three_existing_maximums_are_unaffected_by_a_body_bonus() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	var hp_max := player.hp_max
	var will_max := player.will_max
	var mana_max := player.mana_component.mana_params.max_mana
	player.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 20.0))
	assert_float(player.hp_max).is_equal_approx(hp_max, 0.001)
	assert_float(player.will_max).is_equal_approx(will_max, 0.001)
	assert_float(player.mana_component.mana_params.max_mana).is_equal_approx(mana_max, 0.001)


func test_a_repeated_frame_is_a_no_op() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 20.0))
	player.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 20.0))
	assert_float(player.body_component.body_params.max_body).is_equal_approx(170.0, 0.001)


func test_a_lower_bonus_decays_and_an_omitted_key_returns_to_base() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 20.0))
	player.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 5.0))
	assert_float(player.body_component.body_params.max_body).is_equal_approx(155.0, 0.001)
	player.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0))
	assert_float(player.body_component.body_params.max_body).is_equal_approx(150.0, 0.001)


func test_a_shrunk_body_maximum_clamps_the_current_pool_under_it() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0, null, 20.0))
	player.body_component.current = 170.0
	player.apply_vitals(LinkSupport.make_vitals(0.0, 0.0, 0.0))
	assert_float(player.body_component.current).is_equal_approx(150.0, 0.001)
