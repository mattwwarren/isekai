extends GdUnitTestSuite

# Hit feedback is the first thing in the game that exists only to be *seen*:
# nothing here changes what a verb decides, only how loudly the decision reads.
# So every case drives `VerbController.resolve()` the way the rest of the suites
# do and then reads the visual state back, rather than pinning a tween's
# intermediate values — the only timing assertions are on wall-clock deadlines,
# which are back-dated rather than waited out.
#
# R4 draws the line these cases police: a landed strike whitens the body and
# lurches it away from the attacker; a landed social verb flashes the will bar
# and shivers in place. Neither ever reaches into the other's channel.

const _STRIKE_SHAPE := "sweep"

var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	HitStop.reset()
	DamageNumbers.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_enemy = _spawn_quiet_enemy("enemy:test", Vector2(40.0, 0.0))


func after_test() -> void:
	EventSink.clear()
	HitStop.reset()
	DamageNumbers.clear()


func test_a_landed_strike_flashes_knocks_back_and_spawns_one_number() -> void:
	var params := _feedback_params()
	var before_hp := _player.hp
	_enemy.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _player})
	var dealt := before_hp - _player.hp
	(
		assert_float(dealt)
		. override_failure_message("the strike has to land for there to be feedback to assert on")
		. is_greater(0.0)
	)
	await _settle()

	var remaining := _player.hit_feedback_component._flash_until_ms - Time.get_ticks_msec()
	(
		assert_int(remaining)
		. override_failure_message("a struck body flashes for the strike profile's flash_ms")
		. is_between(params.strike.flash_ms - 60, params.strike.flash_ms)
	)
	TestSupport.assert_color(
		self, _body_of(_player).color, params.strike.flash_color, "a struck body flashes white"
	)
	(
		assert_int(_player.hit_feedback_component._will_flash_until_ms)
		. override_failure_message("a strike must never touch the will bar's flash (R4)")
		. is_equal(0)
	)

	var component := _player.hit_feedback_component
	(
		assert_float(component.last_offset_target.length())
		. override_failure_message("the lurch is the strike profile's knockback_px")
		. is_equal_approx(params.strike.knockback_px, 0.001)
	)
	(
		assert_float(component.last_offset_target.x)
		. override_failure_message("a body struck from the east lurches west, away from the blow")
		. is_less(0.0)
	)
	(
		assert_bool(component.is_offset_tween_running())
		. override_failure_message("the knockback should be a live tween, not a teleport")
		. is_true()
	)

	await component.offset_tween.finished
	(
		assert_float(_visual_offset_of(_player).position.x)
		. override_failure_message(
			"the knockback has to settle back to zero once its return leg finishes"
		)
		. is_equal_approx(0.0, 0.001)
	)

	assert_int(DamageNumbers.live_count()).is_equal(1)
	var label := DamageNumbers.live_labels()[0]
	assert_str(label.text).is_equal("%d" % roundi(dealt))
	TestSupport.assert_color(
		self, _label_color(label), params.strike.number_color, "an hp number reads red"
	)


func test_a_landed_will_hit_shivers_in_place_and_spawns_a_blue_number() -> void:
	var params := _feedback_params()
	var before_will := _enemy.will
	_player.verb_controller.resolve("intimidate", {"target": _enemy})
	var dealt := before_will - _enemy.will
	(
		assert_float(dealt)
		. override_failure_message("intimidate has to land for there to be feedback to assert on")
		. is_greater(0.0)
	)
	(
		assert_bool(_enemy.is_will_broken())
		. override_failure_message("this case is about an ordinary will hit, not a break")
		. is_false()
	)
	await _settle()

	(
		assert_int(_enemy.hit_feedback_component._flash_until_ms)
		. override_failure_message("a social verb must never whiten the body (R4)")
		. is_equal(0)
	)
	var remaining := _enemy.hit_feedback_component._will_flash_until_ms - Time.get_ticks_msec()
	(
		assert_int(remaining)
		. override_failure_message("a will hit flashes the bar for the will profile's flash_ms")
		. is_between(params.will.flash_ms - 60, params.will.flash_ms)
	)
	TestSupport.assert_color(
		self,
		TestSupport.fill_color(_enemy, "WillBar"),
		params.will.flash_color,
		"a struck will bar flashes blue"
	)

	var component := _enemy.hit_feedback_component
	(
		assert_float(component.last_offset_target.length())
		. override_failure_message("the shiver's peak is the will profile's shiver_px")
		. is_equal_approx(params.will.shiver_px, 0.001)
	)
	var label := DamageNumbers.live_labels()[0]
	assert_str(label.text).is_equal("%d" % roundi(dealt))
	TestSupport.assert_color(
		self, _label_color(label), params.will.number_color, "a will number reads blue"
	)

	# The waveform's whole point is that it ends where it started: a square that
	# was talked at should not have drifted across the floor by the end of it.
	await component.offset_tween.finished
	(
		assert_float(_visual_offset_of(_enemy).position.x)
		. override_failure_message("the shiver has to settle at exactly zero net displacement")
		. is_equal_approx(0.0, 0.001)
	)


func test_hit_stop_disables_viewport_updates_on_an_ordinary_landed_strike() -> void:
	var params := _feedback_params()
	_enemy.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _player})
	await _settle()

	(
		assert_int(_viewport_update_mode())
		. override_failure_message("a landed strike should freeze the local client's viewport")
		. is_equal(RenderingServer.VIEWPORT_UPDATE_DISABLED)
	)
	assert_int(HitStop.last_duration_ms).is_equal(params.strike.hit_stop_ms)

	# Back-dating the deadline beats waiting on a real clock, the same idiom the
	# parry suite uses: what is under test is "now >= deadline", not 60ms.
	HitStop.until_ms = Time.get_ticks_msec() - 1
	await get_tree().process_frame
	(
		assert_int(_viewport_update_mode())
		. override_failure_message("the freeze has to lift once its deadline passes")
		. is_equal(RenderingServer.VIEWPORT_UPDATE_WHEN_VISIBLE)
	)
	assert_bool(HitStop.is_armed()).is_false()


func test_hit_stop_is_longer_on_a_parry_success() -> void:
	var params := _feedback_params()
	_player.verb_controller.resolve("block", {})
	_enemy.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _player})
	await _settle()

	(
		assert_int(HitStop.last_duration_ms)
		. override_failure_message("a parry is the read the fight turns on, so it holds longest")
		. is_equal(params.parry_hit_stop_ms)
	)
	(
		assert_int(params.parry_hit_stop_ms)
		. override_failure_message("a parry freeze that did not outlast an ordinary hit is no read")
		. is_greater(params.strike.hit_stop_ms)
	)
	# A parry is a defensive success, not damage taken: nothing lands, so none of
	# the struck-body channels may fire.
	assert_int(_player.hit_feedback_component._flash_until_ms).is_equal(0)
	assert_int(DamageNumbers.live_count()).is_equal(0)


func test_hit_stop_never_arms_when_game_bootstrap_reports_headless_server() -> void:
	HitStop.headless_override = HitStop.HeadlessOverride.FORCE_SERVER
	_enemy.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _player})
	await _settle()

	(
		assert_int(HitStop.arm_count)
		. override_failure_message("a headless server has no viewport to freeze")
		. is_equal(0)
	)
	assert_bool(HitStop.is_armed()).is_false()
	assert_int(_viewport_update_mode()).is_equal(RenderingServer.VIEWPORT_UPDATE_WHEN_VISIBLE)


func test_damage_number_pool_caps_at_eight_live_and_recycles_the_oldest() -> void:
	var cap := _feedback_params().pool_cap
	for i in cap:
		DamageNumbers.request(_player, float(i + 1), "hp", Color.RED)
	assert_int(DamageNumbers.live_count()).is_equal(cap)

	var oldest := DamageNumbers.live_labels()[0]
	var before_ids := _live_label_ids()
	DamageNumbers.request(_player, 99.0, "hp", Color.RED)

	(
		assert_int(DamageNumbers.live_count())
		. override_failure_message("the pool must never grow past its cap")
		. is_equal(cap)
	)
	(
		assert_array(_live_label_ids())
		. override_failure_message("a ninth number recycles a pooled label, it does not allocate")
		. is_equal(before_ids)
	)
	(
		assert_str(oldest.text)
		. override_failure_message("the oldest live number is the one recycled")
		. is_equal("99")
	)


## A number that exists in `_live` but draws behind the floor is not feedback,
## and every presence-only assertion in this suite passes on exactly that bug —
## so this case asserts the thing a pixel actually depends on. The pool is an
## autoload, which means it enters the tree before any arena does; 2D siblings
## resolve ties in tree order, so at a default `z_index` its labels sit under
## every ColorRect the arena draws. Only an explicit `z_index` puts them back on
## top, and it has to beat the struck body itself, not merely the ground.
func test_a_spawned_number_draws_above_the_body_it_reports_on() -> void:
	_enemy.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _player})
	await _settle()

	assert_int(DamageNumbers.live_count()).is_equal(1)
	var label := DamageNumbers.live_labels()[0]
	(
		assert_int(label.z_index)
		. override_failure_message(
			"a pooled number spawns before the arena does, so tree order buries it"
		)
		. is_greater(_body_of(_player).z_index)
	)
	(
		assert_bool(label.visible)
		. override_failure_message("a number nobody can see is not a feedback channel")
		. is_true()
	)
	assert_float(label.modulate.a).is_greater(0.0)


## P4 zooms the camera out, so the number carries its own size rather than
## inheriting whatever the project default happens to be by then, and it clears
## the body by enough that it never covers the flash it is reporting.
func test_a_spawned_number_carries_a_readable_size_and_clears_the_body() -> void:
	# Read without awaiting a frame: the drift tween starts moving the label the
	# moment it is live, so a settled label no longer sits where it spawned.
	DamageNumbers.request(_player, 7.0, "hp", Color.RED)

	var label := DamageNumbers.live_labels()[0]
	assert_int(label.get_theme_font_size("font_size")).is_equal(DamageNumbers.NUMBER_FONT_SIZE)
	(
		assert_float(label.position.y - _player.global_position.y)
		. override_failure_message("a number has to spawn clear of the body underneath it")
		. is_equal_approx(-DamageNumbers.NUMBER_CLEARANCE_PX, 0.001)
	)


## The bug this case exists for: the lurch used to start on the same frame as the
## freeze, so its whole out-leg — the 80ms that carries the entire 6px — played
## behind a viewport that was not drawing, and the body was already most of the
## way home by the time the picture came back. Stepped on the tween's own clock
## rather than on real frames, because what is under test is where the lurch has
## got to at a given point in the animation, and a frame's delta is not a number
## this suite controls.
func test_the_knockback_lurch_waits_out_the_hit_stop_freeze() -> void:
	var params := _feedback_params()
	_enemy.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _player})
	# By hand rather than by awaiting a frame, so the tween is caught at exactly
	# zero elapsed time instead of wherever the scheduler happened to leave it.
	var component := _player.hit_feedback_component
	component._process(0.0)
	var tween := component.offset_tween
	assert_object(tween).is_not_null()
	tween.pause()

	var freeze_seconds := params.strike.hit_stop_ms / 1000.0
	tween.custom_step(freeze_seconds * 0.5)
	(
		assert_float(_visual_offset_of(_player).position.length())
		. override_failure_message("a lurch spent behind a frozen viewport is a lurch nobody sees")
		. is_equal_approx(0.0, 0.001)
	)

	tween.custom_step(freeze_seconds * 0.5 + params.strike.knockback_out_ms / 1000.0)
	(
		assert_float(_visual_offset_of(_player).position.length())
		. override_failure_message("the lurch has to reach its full peak once the picture is back")
		. is_equal_approx(params.strike.knockback_px, 0.05)
	)


func test_two_hits_in_one_frame_each_flash_and_number_but_hit_stop_arms_once() -> void:
	var west := _spawn_quiet_enemy("enemy:west", Vector2(-40.0, 0.0))

	_player.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _enemy})
	west.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _player})
	await _settle()

	(
		assert_int(_player.hit_feedback_component._flash_until_ms)
		. override_failure_message("the struck player still gets its own flash")
		. is_greater(0)
	)
	(
		assert_int(_enemy.hit_feedback_component._flash_until_ms)
		. override_failure_message("the struck enemy still gets its own flash")
		. is_greater(0)
	)
	assert_int(DamageNumbers.live_count()).is_equal(2)
	(
		assert_int(HitStop.arm_count)
		. override_failure_message("two bodies struck in one frame share one viewport freeze")
		. is_equal(1)
	)


## Every case here awaits real frames, and an enemy left to its own devices will
## spend them attacking — which lands verbs this suite never asked for and adds
## flashes and numbers to the ones it is counting. `_physics_process` is the
## only thing driving `EnemySquare.tick()`, so switching it off leaves the body
## fully intact as a target while making the frames deterministic.
func _spawn_quiet_enemy(actor_id: String, offset: Vector2) -> EnemySquare:
	var enemy := auto_free(TestSupport.make_enemy(actor_id)) as EnemySquare
	add_child(enemy)
	enemy.set_physics_process(false)
	enemy.global_position = _player.global_position + offset
	return enemy


## The component diffs hp/will in its own `_process`, which runs after the parent
## Actor's — so a hit landed between frames is detected on the next tick and
## drawn on the one after it. A third frame is slack, not signal: the strike
## case now awaits a real knockback tween to completion before the suite
## reaches the will-hit case, and that real wait left the will profile's 60ms
## flash margin too thin to survive on exactly two frames.
func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame


func _feedback_params() -> FeedbackParams:
	return _player.hit_feedback_component.feedback_params


func _body_of(actor: Actor) -> ColorRect:
	return actor.get_node("VisualOffset/Body") as ColorRect


func _visual_offset_of(actor: Actor) -> Node2D:
	return actor.get_node("VisualOffset") as Node2D


func _label_color(label: Label) -> Color:
	return label.get_theme_color("font_color")


func _live_label_ids() -> Array:
	var ids: Array = []
	for label in DamageNumbers.live_labels():
		ids.append(label.get_instance_id())
	ids.sort()
	return ids


func _viewport_update_mode() -> int:
	return RenderingServer.viewport_get_update_mode(get_tree().root.get_viewport_rid())
