extends GdUnitTestSuite

# Playtest round 1 read the telegraph bar as a sliver, and a tell nobody can see
# is a reflex test rather than a fight. The pose is the signal now: the body
# squashes, a red outline grows over the tell's whole length, the final window
# flashes, and the shape the attack will take is previewed. All of it is a pure
# function of the state machine, so the suite reads it without a viewport.

const STEP := 1.0 / 60.0


func before_test() -> void:
	EventSink.clear()
	HitStop.reset()
	DamageNumbers.clear()


func after_test() -> void:
	EventSink.clear()
	HitStop.reset()
	DamageNumbers.clear()


func test_telegraph_start_sets_the_squash_and_grows_the_outline_from_zero() -> void:
	var fixture := _fixture()
	var enemy: EnemySquare = fixture["enemy"]
	enemy.begin_telegraph(0, fixture["player"])

	assert_vector(enemy.squash_scale()).is_equal(enemy.feedback_params.windup_squash_scale)
	(
		assert_float(enemy.windup_outline_width_px())
		. override_failure_message("the outline has to start from nothing and grow with the tell")
		. is_equal_approx(0.0, 0.001)
	)


func test_the_outline_width_tracks_telegraph_progress() -> void:
	var fixture := _fixture()
	var enemy: EnemySquare = fixture["enemy"]
	var max_px := enemy.feedback_params.windup_outline_max_px
	for tier in enemy.telegraph_params.tier_count():
		enemy.begin_telegraph(tier, fixture["player"])
		enemy.tick(enemy.telegraph_params.ms_for_tier(tier) / 1000.0 * 0.5)
		(
			assert_float(enemy.windup_outline_width_px())
			. override_failure_message("tier %d: half the tell should be half the outline" % tier)
			. is_equal_approx(max_px * 0.5, max_px * 0.05)
		)


func test_telegraph_end_restores_the_squash_and_the_outline() -> void:
	var fixture := _fixture()
	var enemy: EnemySquare = fixture["enemy"]
	_run_one_attack_cycle(enemy, fixture["player"])

	assert_int(enemy.state).is_equal(EnemySquare.State.COOLDOWN)
	(
		assert_vector(enemy.squash_scale())
		. override_failure_message("a resolved attack has to leave the body unsquashed")
		. is_equal(Vector2.ONE)
	)
	assert_float(enemy.windup_outline_width_px()).is_equal_approx(0.0, 0.001)


## `enter_break_state()` bypasses `_enter()` entirely (see
## `EnemySquare._on_break_entered`), so it is the one telegraph exit that could
## strand the square mid-pose if the pose were stored rather than derived.
func test_a_will_break_mid_telegraph_also_restores_the_pose() -> void:
	var fixture := _fixture()
	var enemy: EnemySquare = fixture["enemy"]
	enemy.begin_telegraph(0, fixture["player"])
	enemy.tick(enemy.telegraph_params.ms_for_tier(0) / 1000.0 * 0.5)

	enemy.enter_break_state(SocialParams.FLEE_STATE, 1000)

	(
		assert_vector(enemy.squash_scale())
		. override_failure_message("a break mid-tell left the square stuck in its wind-up pose")
		. is_equal(Vector2.ONE)
	)
	assert_float(enemy.windup_outline_width_px()).is_equal_approx(0.0, 0.001)
	assert_bool(enemy.is_in_attack_flash()).is_false()


func test_the_final_window_flashes_the_attack_color() -> void:
	var fixture := _fixture()
	var enemy: EnemySquare = fixture["enemy"]
	var span_ms := float(enemy.telegraph_params.ms_for_tier(0))
	var window_ms := float(enemy.feedback_params.windup_flash_window_ms)
	enemy.begin_telegraph(0, fixture["player"])

	enemy.tick((span_ms - window_ms - 50.0) / 1000.0)
	(
		assert_bool(enemy.is_in_attack_flash())
		. override_failure_message("the flash fired before the final window opened")
		. is_false()
	)

	enemy.tick(100.0 / 1000.0)
	(
		assert_bool(enemy.is_in_attack_flash())
		. override_failure_message("the final window should be flashing the attack colour")
		. is_true()
	)
	assert_that(enemy.body_color()).is_equal(enemy.feedback_params.windup_flash_color)


func test_a_sweep_previews_an_arc() -> void:
	_assert_shape_previews(Attack.SHAPE_SWEEP, WindupPreview.KIND_ARC)


func test_a_swing_previews_a_line() -> void:
	_assert_shape_previews(Attack.SHAPE_SWING, WindupPreview.KIND_LINE)


func test_there_is_no_preview_outside_a_telegraph() -> void:
	var fixture := _fixture()
	var enemy: EnemySquare = fixture["enemy"]
	var preview: WindupPreview = enemy.get_node("WindupPreview")

	assert_str(preview.preview_kind()).is_equal(WindupPreview.KIND_NONE)
	_run_one_attack_cycle(enemy, fixture["player"])
	(
		assert_str(preview.preview_kind())
		. override_failure_message("the preview outlived the tell it was previewing")
		. is_equal(WindupPreview.KIND_NONE)
	)


## The pose and its outline have to read as one shape, so the outline is traced
## from the squashed silhouette rather than the body's resting bounds.
func test_the_outline_traces_the_squashed_silhouette() -> void:
	var fixture := _fixture()
	var enemy: EnemySquare = fixture["enemy"]
	var rest := enemy.windup_outline_rect()
	enemy.begin_telegraph(0, fixture["player"])
	var squashed := enemy.windup_outline_rect()

	var squash := enemy.feedback_params.windup_squash_scale
	assert_float(squashed.size.x).is_equal_approx(rest.size.x * squash.x, 0.001)
	assert_float(squashed.size.y).is_equal_approx(rest.size.y * squash.y, 0.001)
	(
		assert_vector(squashed.get_center())
		. override_failure_message("the squash has to stay centred on the body it belongs to")
		. is_equal_approx(rest.get_center(), Vector2.ONE * 0.001)
	)


## R1's regression proof. `Body` hangs off `VisualOffset`, which the knockback
## tween drives — so an outline built by adding the *enemy's* own
## `global_position` to the body's local one skips that displacement entirely and
## the outline is left behind by up to the whole lurch. Stepped on the tween's
## own clock rather than on real frames, the same idiom the hit-feedback suite
## uses, so the lurch is caught at its peak instead of wherever a scheduler left it.
func test_the_outline_tracks_the_body_through_a_knockback_lurch() -> void:
	var fixture := _fixture()
	var enemy: EnemySquare = fixture["enemy"]
	var player: PlayerActor = fixture["player"]
	enemy.begin_telegraph(0, player)
	var at_rest := enemy.windup_outline_rect().get_center()

	player.verb_controller.resolve("strike", {"shape": Attack.SHAPE_SWEEP, "target": enemy})
	var component := enemy.hit_feedback_component
	component._process(0.0)
	var tween := component.offset_tween
	assert_object(tween).is_not_null()
	tween.pause()

	var params := enemy.feedback_params
	tween.custom_step((params.strike.hit_stop_ms + params.strike.knockback_out_ms) / 1000.0)
	var visual_offset := enemy.get_node("VisualOffset") as Node2D
	(
		assert_float(visual_offset.position.length())
		. override_failure_message(
			"the lurch has to have moved for the outline to be able to lag it"
		)
		. is_greater(0.0)
	)
	(
		assert_vector(enemy.windup_outline_rect().get_center() - at_rest)
		. override_failure_message("the outline stayed put while the body it traces lurched away")
		. is_equal_approx(visual_offset.position, Vector2.ONE * 0.001)
	)


func _assert_shape_previews(shape: String, expected_kind: String) -> void:
	var fixture := _fixture()
	var enemy: EnemySquare = fixture["enemy"]
	enemy.next_shape = shape
	enemy.begin_telegraph(0, fixture["player"])

	var preview: WindupPreview = enemy.get_node("WindupPreview")
	(
		assert_str(preview.preview_kind())
		. override_failure_message("a %s should preview a %s" % [shape, expected_kind])
		. is_equal(expected_kind)
	)
	(
		assert_float(preview.preview_radius_px())
		. override_failure_message("a preview of nothing is not a read")
		. is_greater(0.0)
	)
	assert_vector(preview.facing_direction()).is_equal_approx(Vector2.RIGHT, Vector2.ONE * 0.001)


## The square is parked to the player's left, so the direction it faces has one
## known answer (`Vector2.RIGHT`) the preview assertions can pin.
func _fixture() -> Dictionary:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy())
	add_child(enemy)
	enemy.global_position = player.global_position - Vector2(20.0, 0.0)
	enemy.aim_at(player)
	return {"player": player, "enemy": enemy}


func _run_one_attack_cycle(enemy: EnemySquare, player: PlayerActor) -> void:
	enemy.begin_telegraph(0, player)
	enemy.tick(enemy.telegraph_params.ms_for_tier(0) / 1000.0)
	enemy.tick(STEP)
