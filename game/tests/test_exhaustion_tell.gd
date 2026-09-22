extends GdUnitTestSuite

# RFC 0006 B5: exhaustion has to be readable on the body before a checkpoint
# fires on it. The tell is a pure reading of `ExhaustionComponent.current`
# through the same four checkpoints and `RedRoll.onset_chance` the rolls use, so
# these pin the mapping directly and then once through a real frame.

## Enough headroom over the strike flash that a slow headless frame cannot fail
## the assertion that the flash has finished.
const _FLASH_SLACK_S := 0.1
const _TOLERANCE := 0.002


func before_test() -> void:
	HitStop.reset()
	DamageNumbers.clear()


func after_test() -> void:
	HitStop.reset()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_no_tell_below_woozy_checkpoint() -> void:
	var actor := _enemy_in_tree()
	var base := actor.body_color()
	for exhaustion: float in [0.0, 19.9]:
		actor.exhaustion_component.current = exhaustion
		TestSupport.assert_color(
			self,
			actor.exhaustion_component.tell_color(base),
			base,
			"no tint below the woozy checkpoint (exhaustion %s)" % exhaustion
		)
		for t_ms: int in [0, 17, 30, 250, 9999]:
			(
				assert_vector(actor.exhaustion_component.tremor_offset(t_ms))
				. override_failure_message("no tremor below the woozy checkpoint")
				. is_equal(Vector2.ZERO)
			)


func test_tell_blends_toward_woozy_tint_partway_to_the_next_checkpoint() -> void:
	var actor := _enemy_in_tree()
	var params := actor.exhaustion_component.exhaustion_params
	actor.exhaustion_component.current = (params.woozy_at + params.steeper_odds_at) / 2.0
	var base := actor.body_color()
	TestSupport.assert_color(
		self,
		actor.exhaustion_component.tell_color(base),
		base.lerp(actor.exhaustion_component.tell_params.woozy_tint, 0.5),
		"halfway to steeper odds is half the woozy tint"
	)


func test_tell_reaches_full_stage_tint_at_each_checkpoint_boundary() -> void:
	var actor := _enemy_in_tree()
	var tell := actor.exhaustion_component.tell_params
	var base := actor.body_color()
	var saturated_through := {
		40.0: base.lerp(tell.woozy_tint, 1.0),
		60.0: base.lerp(tell.woozy_tint, 1.0).lerp(tell.steeper_odds_tint, 1.0),
		80.0:
		base.lerp(tell.woozy_tint, 1.0).lerp(tell.steeper_odds_tint, 1.0).lerp(
			tell.dark_energy_tint, 1.0
		),
		100.0:
		(
			base
			. lerp(tell.woozy_tint, 1.0)
			. lerp(tell.steeper_odds_tint, 1.0)
			. lerp(tell.dark_energy_tint, 1.0)
			. lerp(tell.bodily_harm_tint, 1.0)
		),
	}
	for exhaustion: float in saturated_through:
		actor.exhaustion_component.current = exhaustion
		TestSupport.assert_color(
			self,
			actor.exhaustion_component.tell_color(base),
			saturated_through[exhaustion],
			"every stage below %s is fully saturated" % exhaustion
		)


## Meditation's clear is the only thing that lowers exhaustion short of death,
## and the tell must follow it down with no latch of its own.
func test_tell_reverts_as_exhaustion_falls() -> void:
	var actor := _enemy_in_tree()
	var tell := actor.exhaustion_component.tell_params
	var base := actor.body_color()
	actor.exhaustion_component.current = 90.0
	var deep := actor.exhaustion_component.tell_color(base)

	actor.exhaustion_component.clear_to_depth(50.0)

	(
		assert_float(actor.exhaustion_component.current)
		. override_failure_message("this case needs the clear to land at 40")
		. is_equal_approx(40.0, 0.001)
	)
	var cleared := actor.exhaustion_component.tell_color(base)
	TestSupport.assert_color(
		self, cleared, base.lerp(tell.woozy_tint, 1.0), "the tell follows exhaustion back down"
	)
	(
		assert_bool(cleared.is_equal_approx(deep))
		. override_failure_message("a cleared body must not keep its deeper tint")
		. is_false()
	)


func test_tremor_grows_with_severity_and_is_bounded() -> void:
	var actor := _enemy_in_tree()
	var tell := actor.exhaustion_component.tell_params
	# A quarter period is the sinusoid's peak, so magnitude there is the envelope.
	var peak_ms := int(tell.tremor_period_ms / 4.0)
	var last := 0.0
	for exhaustion: float in [30.0, 50.0, 70.0, 90.0, 100.0]:
		actor.exhaustion_component.current = exhaustion
		var magnitude := actor.exhaustion_component.tremor_offset(peak_ms).length()
		(
			assert_float(magnitude)
			. override_failure_message("tremor has to grow with exhaustion (at %s)" % exhaustion)
			. is_greater(last)
		)
		last = magnitude
		for t_ms in range(0, int(tell.tremor_period_ms) * 2, 7):
			(
				assert_float(actor.exhaustion_component.tremor_offset(t_ms).length())
				. override_failure_message("tremor must never exceed tremor_max_px")
				. is_less_equal(tell.tremor_max_px + 0.0001)
			)
	(
		assert_float(last)
		. override_failure_message("full exhaustion at the peak is the whole envelope")
		. is_equal_approx(tell.tremor_max_px, 0.01)
	)


func test_process_applies_exhaustion_tell_and_hit_flash_still_wins() -> void:
	var actor := _enemy_in_tree()
	var body: ColorRect = actor.get_node("VisualOffset/Body")
	actor.exhaustion_component.current = 90.0

	await get_tree().process_frame
	var tell_color := actor.exhaustion_component.tell_color(actor.body_color())
	TestSupport.assert_color(
		self, body.color, tell_color, "_process never applied the exhaustion tell to Body"
	)

	actor.take_damage(10.0)
	# The component diffs hp in its own `_process`, which runs after the actor's,
	# so the flash reaches the Body on the frame after the one that armed it.
	await get_tree().process_frame
	await get_tree().process_frame
	(
		assert_bool(actor.hit_feedback_component.is_body_flashing())
		. override_failure_message("this case needs a flash that is actually open")
		. is_true()
	)
	TestSupport.assert_color(
		self,
		body.color,
		actor.hit_feedback_component.body_flash_color(),
		"the hit flash has to outrank the exhaustion tell"
	)

	await get_tree().create_timer(_flash_s(actor)).timeout
	await get_tree().process_frame
	TestSupport.assert_color(
		self, body.color, tell_color, "the tell has to come back once the flash lifts"
	)


## The player's colour is an identity that ignores disposition; exhaustion is not
## disposition, so the identity still has to carry it.
func test_player_identity_color_still_carries_the_exhaustion_tell() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	add_child(player)
	player.exhaustion_component.current = 90.0
	var body: ColorRect = player.get_node("VisualOffset/Body")

	(
		assert_bool(
			player.exhaustion_component.tell_color(PlayerActor.COLOR_PLAYER).is_equal_approx(
				PlayerActor.COLOR_PLAYER
			)
		)
		. override_failure_message("an exhausted player must not still read as plain white")
		. is_false()
	)
	await get_tree().process_frame
	(
		assert_bool(body.color.is_equal_approx(PlayerActor.COLOR_PLAYER))
		. override_failure_message("_process drew the exhausted player as plain white")
		. is_false()
	)
	TestSupport.assert_color(
		self,
		body.color,
		player.exhaustion_component.tell_color(PlayerActor.COLOR_PLAYER),
		"the player's drawn body is its identity with the tell over it"
	)


## A remote peer only ever has the synchronised `current` to go on. Two bodies
## that differ in everything else but share that number must read the same, and
## the tell must be exactly the checkpoint curve applied to it.
func test_tell_reads_only_the_replicated_exhaustion_field() -> void:
	var fresh := _enemy_in_tree("enemy:fresh")
	var battered := _enemy_in_tree("enemy:battered")
	battered.hp = 5.0
	battered.will = 1.0
	battered.mana_component.spend(80.0)
	battered.height_layer = HeightLayer.CROUCHED
	for actor: Actor in [fresh, battered]:
		actor.exhaustion_component.current = 70.0

	var base := Actor.COLOR_NEUTRAL
	var params := fresh.exhaustion_component.exhaustion_params
	var tell := fresh.exhaustion_component.tell_params
	var expected := base
	var stages := [
		[params.woozy_at, tell.woozy_tint],
		[params.steeper_odds_at, tell.steeper_odds_tint],
		[params.dark_energy_at, tell.dark_energy_tint],
		[params.bodily_harm_at, tell.bodily_harm_tint],
	]
	for stage: Array in stages:
		var weight := RedRoll.onset_chance(70.0, stage[0], params.onset_ramp)
		expected = expected.lerp(stage[1], weight)

	TestSupport.assert_color(
		self,
		fresh.exhaustion_component.tell_color(base),
		expected,
		"the tell is the checkpoint curve"
	)
	TestSupport.assert_color(
		self,
		battered.exhaustion_component.tell_color(base),
		fresh.exhaustion_component.tell_color(base),
		"nothing but `current` may move the tell"
	)
	assert_vector(battered.exhaustion_component.tremor_offset(40)).is_equal_approx(
		fresh.exhaustion_component.tremor_offset(40), Vector2.ONE * _TOLERANCE
	)


func _enemy_in_tree(actor_id: String = "enemy:test") -> EnemySquare:
	var enemy := auto_free(TestSupport.make_enemy(actor_id)) as EnemySquare
	add_child(enemy)
	# Holds the square still so its own state machine cannot move anything the
	# assertions read.
	enemy.set_physics_process(false)
	return enemy


func _flash_s(actor: Actor) -> float:
	return actor.feedback_params.strike.flash_ms / 1000.0 + _FLASH_SLACK_S
