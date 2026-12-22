extends GdUnitTestSuite

# Hit feedback is the first thing in the game that exists only to be *seen*:
# nothing here changes what a verb decides, only how loudly the decision reads.
# So every case drives `VerbController.resolve()` the way the rest of the suites
# do and then reads the visual state back, rather than pinning a tween's
# intermediate values — the only timing assertions are on wall-clock deadlines,
# which are back-dated rather than waited out. A tween is never awaited on its
# `finished` signal (it fires once, and a tween that ended before the case
# looked never fires it again): `_run_tween_out` steps it to its end on its own
# clock, within a bound.
#
# R4 draws the line these cases police: a landed strike whitens the body and
# lurches it away from the attacker; a landed social verb flashes the will bar
# and shivers in place. Neither ever reaches into the other's channel.

const _STRIKE_SHAPE := "sweep"
const _POSITION_EPSILON := 0.5
## The bound on `_run_tween_out`: 200 steps of 50ms is ten seconds of tween time
## against a longest real tween of about 0.3s (the knockback's 60 + 80 + 160 ms).
const _MAX_TWEEN_STEPS := 200
const _TWEEN_STEP_S := 0.05

var _player: PlayerActor
var _enemy: EnemySquare
var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	HitStop.reset()
	DamageNumbers.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_enemy = _spawn_quiet_enemy("enemy:test", Vector2(40.0, 0.0))


func after_test() -> void:
	if _net != null:
		_net.teardown()
		_net = null
	EventSink.clear()
	HitStop.reset()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_landed_strike_flashes_knocks_back_and_spawns_one_number() -> void:
	var params := _feedback_params()
	var before_hp := _player.hp
	var before_ms := Time.get_ticks_msec()
	_enemy.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _player})
	var dealt := before_hp - _player.hp
	(
		assert_float(dealt)
		. override_failure_message("the strike has to land for there to be feedback to assert on")
		. is_greater(0.0)
	)
	_observe(_player)
	var after_ms := Time.get_ticks_msec()

	(
		assert_int(_player.hit_feedback_component._flash_until_ms)
		. override_failure_message("a struck body flashes for the strike profile's flash_ms")
		. is_between(before_ms + params.strike.flash_ms, after_ms + params.strike.flash_ms)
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

	(
		assert_bool(_run_tween_out(component.offset_tween))
		. override_failure_message("the knockback tween never reached its end")
		. is_true()
	)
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
		self, _label_color(label), UITokens.POOL_HP, "an hp number reads in the HP pool hue"
	)
	assert_str(str(label.get_meta("pool"))).is_equal("hp")


func test_a_landed_will_hit_shivers_in_place_and_spawns_a_blue_number() -> void:
	var params := _feedback_params()
	var before_will := _enemy.will
	var before_ms := Time.get_ticks_msec()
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
	_observe(_enemy)
	var after_ms := Time.get_ticks_msec()

	(
		assert_int(_enemy.hit_feedback_component._flash_until_ms)
		. override_failure_message("a social verb must never whiten the body (R4)")
		. is_equal(0)
	)
	(
		assert_int(_enemy.hit_feedback_component._will_flash_until_ms)
		. override_failure_message("a will hit flashes the bar for the will profile's flash_ms")
		. is_between(before_ms + params.will.flash_ms, after_ms + params.will.flash_ms)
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
	assert_int(DamageNumbers.live_count()).is_equal(1)
	var label := DamageNumbers.live_labels()[0]
	assert_str(label.text).is_equal("%d" % roundi(dealt))
	TestSupport.assert_color(
		self, _label_color(label), UITokens.POOL_WILL, "a will number reads in the will pool hue"
	)
	assert_str(str(label.get_meta("pool"))).is_equal("will")

	# The waveform's whole point is that it ends where it started: a square that
	# was talked at should not have drifted across the floor by the end of it.
	(
		assert_bool(_run_tween_out(component.offset_tween))
		. override_failure_message("the shiver tween never reached its end")
		. is_true()
	)
	(
		assert_float(_visual_offset_of(_enemy).position.x)
		. override_failure_message("the shiver has to settle at exactly zero net displacement")
		. is_equal_approx(0.0, 0.001)
	)


func test_hit_stop_disables_viewport_updates_on_an_ordinary_landed_strike() -> void:
	var params := _feedback_params()
	_enemy.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _player})
	_observe(_player)

	(
		assert_int(_viewport_update_mode())
		. override_failure_message("a landed strike should freeze the local client's viewport")
		. is_equal(RenderingServer.VIEWPORT_UPDATE_DISABLED)
	)
	assert_int(HitStop.last_duration_ms).is_equal(params.strike.hit_stop_ms)

	# Back-dating the deadline beats waiting on a real clock, the same idiom the
	# parry suite uses: what is under test is "now >= deadline", not 60ms.
	HitStop.until_ms = Time.get_ticks_msec() - 1
	# Two: the first may resume ahead of the autoload's own `_process`.
	await get_tree().process_frame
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
	_observe(_player)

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
	# No explicit restore needed: `after_test` calls `HitStop.reset()` on every
	# case, and `reset()` sets `headless_override` back to `AUTO`.
	HitStop.headless_override = HitStop.HeadlessOverride.FORCE_SERVER
	_enemy.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _player})
	_observe(_player)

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
		DamageNumbers.request(_player, float(i + 1), "hp")
	assert_int(DamageNumbers.live_count()).is_equal(cap)

	var oldest := DamageNumbers.live_labels()[0]
	var before_ids := _live_label_ids()
	DamageNumbers.request(_player, 99.0, "hp")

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
	_observe(_player)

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
	(
		assert_bool(label.is_inside_tree())
		. override_failure_message("visible/z_index/alpha all pass on a label that was never added")
		. is_true()
	)


## P4 zooms the camera out, so the number carries its own size rather than
## inheriting whatever the project default happens to be by then, and it clears
## the body by enough that it never covers the flash it is reporting.
func test_a_spawned_number_carries_a_readable_size_and_clears_the_body() -> void:
	# Read without awaiting a frame: the drift tween starts moving the label the
	# moment it is live, so a settled label no longer sits where it spawned.
	DamageNumbers.request(_player, 7.0, "hp")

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


## A `Tween.finished` that already fired never fires again, so a case that awaits
## it on a tween which ended before the case looked waits out gdUnit4's whole case
## timeout. The helper has to treat an ended tween as done.
func test_a_shiver_that_was_over_before_the_case_looked_still_settles_at_zero() -> void:
	_player.verb_controller.resolve("intimidate", {"target": _enemy})
	var component := _enemy.hit_feedback_component
	component._process(0.0)
	var tween := component.offset_tween
	assert_object(tween).is_not_null()
	tween.pause()
	tween.custom_step(10.0)

	(
		assert_bool(_run_tween_out(tween))
		. override_failure_message("a tween that had already ended counts as run out")
		. is_true()
	)
	assert_float(_visual_offset_of(_enemy).position.x).is_equal_approx(0.0, 0.001)


func test_running_a_tween_out_finishes_one_that_is_mid_flight() -> void:
	var node: Node2D = auto_free(Node2D.new())
	add_child(node)
	var tween := node.create_tween()
	tween.tween_property(node, "position:x", 12.0, 0.3)

	assert_bool(_run_tween_out(tween)).is_true()
	assert_float(node.position.x).is_equal_approx(12.0, 0.001)


func test_running_a_tween_out_gives_up_on_a_tween_that_never_ends() -> void:
	var node: Node2D = auto_free(Node2D.new())
	add_child(node)
	var tween := node.create_tween()
	tween.set_loops(0)
	tween.tween_property(node, "position:x", 12.0, 0.3)

	(
		assert_bool(_run_tween_out(tween))
		. override_failure_message("a tween with no end has to be given up on, not waited for")
		. is_false()
	)
	tween.kill()


func test_two_hits_in_one_frame_each_flash_and_number_but_hit_stop_arms_once() -> void:
	var west := _spawn_quiet_enemy("enemy:west", Vector2(-40.0, 0.0))

	_player.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _enemy})
	west.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _player})
	_observe(_player)
	_observe(_enemy)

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


## The regression this cycle's fix closes: `last_hit_from_position` was written
## only on the authority, as a plain var never added to either scene's
## `SceneReplicationConfig` — so a non-authority peer's copy never moved off
## `Vector2.ZERO`, and its own `HitFeedbackComponent` lurched away from world
## origin instead of away from the attacker. Moving the target off the origin
## first is what makes the two directions actually diverge; at the origin the
## bug and the fix would have pointed the same way by coincidence.
func test_a_non_authority_peer_lurches_away_from_the_attacker_not_the_origin() -> void:
	_net = NetLoopback.new(get_tree())
	var client_actor := await _net.spawn_client_owned_player()
	(
		assert_object(client_actor)
		. override_failure_message("NetLoopback failed to spawn a client-owned player")
		. is_not_null()
	)
	var server_actor: Actor = _net.server_arena.actor_for_peer(client_actor.owner_peer_id)

	var moved := Vector2(200.0, 40.0)
	client_actor.position = moved
	await _net.pump_until(
		func() -> bool: return server_actor.global_position.distance_to(moved) < _POSITION_EPSILON
	)

	var attacker := TestSupport.add_enemy_to_arena(
		_net.server_arena, "enemy:attacker", server_actor.global_position + Vector2(40.0, 0.0)
	)
	auto_free(attacker)
	attacker.set_physics_process(false)

	attacker.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": server_actor})
	var expected_hp := server_actor.hp
	var expected_from := attacker.global_position
	(
		assert_float(expected_hp)
		. override_failure_message("the strike has to land on the server for anything to replicate")
		. is_less(100.0)
	)

	await _net.pump_until(
		func() -> bool:
			return (
				is_equal_approx(client_actor.hp, expected_hp)
				and (
					client_actor.last_hit_from_position.distance_to(expected_from)
					< _POSITION_EPSILON
				)
			)
	)
	(
		assert_vector(client_actor.last_hit_from_position)
		. override_failure_message("last_hit_from_position never replicated to the remote mirror")
		. is_equal_approx(expected_from, Vector2(_POSITION_EPSILON, _POSITION_EPSILON))
	)

	_observe(client_actor)

	var component := client_actor.hit_feedback_component
	(
		assert_bool(component.is_offset_tween_running())
		. override_failure_message(
			"the remote peer's own feedback component must fire the lurch too"
		)
		. is_true()
	)
	var expected_direction := (client_actor.global_position - expected_from).normalized()
	(
		assert_vector(component.last_offset_target.normalized())
		. override_failure_message(
			"a remote peer's lurch must point away from the attacker, not away from world origin"
		)
		. is_equal_approx(expected_direction, Vector2(0.01, 0.01))
	)


## The duplicate finding's other half: `last_parry_at_ms` has the same gap, so a
## remote peer never got the hit-stop hold for a parry it only observed.
func test_a_non_authority_peer_observes_a_parry_the_same_moment_the_authority_does() -> void:
	_net = NetLoopback.new(get_tree())
	var client_actor := await _net.spawn_client_owned_player()
	(
		assert_object(client_actor)
		. override_failure_message("NetLoopback failed to spawn a client-owned player")
		. is_not_null()
	)
	var server_actor: Actor = _net.server_arena.actor_for_peer(client_actor.owner_peer_id)

	server_actor.verb_controller.resolve_parry(null)
	var expected_at := server_actor.last_parry_at_ms
	(
		assert_int(expected_at)
		. override_failure_message("resolve_parry never landed on the server (insufficient mana?)")
		. is_greater(0)
	)

	await _net.pump_until(func() -> bool: return client_actor.last_parry_at_ms == expected_at)

	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame

	(
		assert_int(client_actor.hit_feedback_component._prev_parry_at_ms)
		. override_failure_message(
			"the remote peer's own feedback component never observed the replicated parry"
		)
		. is_equal(expected_at)
	)


func test_a_landed_strike_shakes_the_local_players_camera_by_the_hp_shake_px() -> void:
	var client_actor := await _spawn_local_player()
	var params := client_actor.feedback_params
	var component := client_actor.hit_feedback_component
	var before_ms := Time.get_ticks_msec()
	await _strike_the_local_player(client_actor)
	var after_ms := Time.get_ticks_msec()

	(
		assert_bool(component.is_camera_shaking())
		. override_failure_message("a landed strike has to shake the camera it landed in front of")
		. is_true()
	)
	(
		assert_float(component.camera_shake_magnitude_px())
		. override_failure_message("an hp hit shakes by the hp magnitude, not the will one")
		. is_equal_approx(params.camera_shake_hp_px, 0.001)
	)
	# The shake waits the hit-stop freeze out before it starts, the same way the
	# knockback lurch does, so its window covers both.
	var window := params.strike.hit_stop_ms + params.camera_shake_ms
	(
		assert_int(component._camera_shake_until_ms)
		. override_failure_message("the shake runs for the freeze plus the params' camera_shake_ms")
		. is_between(before_ms + window, after_ms + window)
	)


func test_a_landed_will_hit_shakes_the_local_players_camera_by_the_will_shake_px() -> void:
	var client_actor := await _spawn_local_player()
	var params := client_actor.feedback_params
	var component := client_actor.hit_feedback_component
	var server_actor: Actor = _net.server_arena.actor_for_peer(client_actor.owner_peer_id)
	var talker := _spawn_server_attacker(server_actor)

	talker.verb_controller.resolve("intimidate", {"target": server_actor})
	var expected_will := server_actor.will
	(
		assert_float(expected_will)
		. override_failure_message("intimidate has to land on the server for anything to replicate")
		. is_less(server_actor.will_max)
	)
	await _net.pump_until(func() -> bool: return is_equal_approx(client_actor.will, expected_will))
	_observe(client_actor)

	(
		assert_bool(component.is_camera_shaking())
		. override_failure_message("a landed will hit shakes the camera too, more gently")
		. is_true()
	)
	(
		assert_float(component.camera_shake_magnitude_px())
		. override_failure_message("a will hit shakes by the will magnitude, not the hp one")
		. is_equal_approx(params.camera_shake_will_px, 0.001)
	)
	(
		assert_float(params.camera_shake_will_px)
		. override_failure_message("a social hit that shook as hard as a strike would read as one")
		. is_less(params.camera_shake_hp_px)
	)


## The same bug the knockback lurch already has a case for, one channel over: the
## freeze disables viewport updates, so a shake that started under it would spend
## half its 120ms behind a picture that is not drawing. Stepped on the tween's own
## clock rather than on real frames, for the same reason that case is.
func test_the_camera_shake_waits_out_the_hit_stop_freeze() -> void:
	var params := _feedback_params()
	var camera := _player.get_node_or_null("Camera2D") as Camera2D
	(
		assert_object(camera)
		. override_failure_message("this case needs a camera on the struck body to shake")
		. is_not_null()
	)
	_enemy.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _player})
	var component := _player.hit_feedback_component
	component._process(0.0)
	var tween := component.camera_shake_tween
	assert_object(tween).is_not_null()
	tween.pause()

	tween.custom_step(params.strike.hit_stop_ms / 1000.0 * 0.9)
	(
		assert_float(camera.offset.length())
		. override_failure_message("a shake spent behind a frozen viewport is a shake nobody sees")
		. is_equal_approx(0.0, 0.001)
	)

	# Both boundary samples above stay at zero whether or not a shake ever
	# fires — a silent no-op `_shake_camera` would pass them unchanged. This
	# mid-window sample is the one that actually proves a shake is playing.
	tween.custom_step(
		params.strike.hit_stop_ms / 1000.0 * 0.1 + params.camera_shake_ms / 1000.0 * 0.4
	)
	(
		assert_float(camera.offset.length())
		. override_failure_message("the shake never displaced the camera while it was active")
		. is_greater(0.0)
	)

	tween.custom_step(params.camera_shake_ms / 1000.0 * 0.6)
	(
		assert_float(camera.offset.length())
		. override_failure_message("the shake has to hand the camera back where it found it")
		. is_equal_approx(0.0, 0.001)
	)


## The same component runs on every body in the fight, and only the one this
## peer controls carries a `Camera2D` — an enemy never does. So the shake has to
## be a no-op there rather than a crash on a node that is not present.
func test_camera_shake_never_arms_without_a_local_camera() -> void:
	_player.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": _enemy})
	_observe(_enemy)

	var component := _enemy.hit_feedback_component
	(
		assert_object(_enemy.get_node_or_null("Camera2D"))
		. override_failure_message("an enemy carrying a camera would make this case vacuous")
		. is_null()
	)
	(
		assert_int(component._flash_until_ms)
		. override_failure_message("the strike has to land for the no-shake claim to mean anything")
		. is_greater(0)
	)
	(
		assert_bool(component.is_camera_shaking())
		. override_failure_message("a body with no camera on it must not arm a camera shake")
		. is_false()
	)
	assert_float(component.camera_shake_magnitude_px()).is_equal_approx(0.0, 0.001)


func _spawn_local_player() -> Actor:
	_net = NetLoopback.new(get_tree())
	var client_actor := await _net.spawn_client_owned_player()
	(
		assert_object(client_actor)
		. override_failure_message("NetLoopback failed to spawn a client-owned player")
		. is_not_null()
	)
	return client_actor


## The authority is the only side that may write damage (D-AUTH), so every hit
## in these cases lands on the server's mirror and reaches the local body the
## way a real one would — through replication.
func _strike_the_local_player(client_actor: Actor) -> void:
	var server_actor: Actor = _net.server_arena.actor_for_peer(client_actor.owner_peer_id)
	var attacker := _spawn_server_attacker(server_actor)
	attacker.verb_controller.resolve("strike", {"shape": _STRIKE_SHAPE, "target": server_actor})
	var expected_hp := server_actor.hp
	(
		assert_float(expected_hp)
		. override_failure_message("the strike has to land on the server for anything to replicate")
		. is_less(100.0)
	)
	await _net.pump_until(func() -> bool: return is_equal_approx(client_actor.hp, expected_hp))
	_observe(client_actor)


func _spawn_server_attacker(server_actor: Actor) -> EnemySquare:
	var attacker := TestSupport.add_enemy_to_arena(
		_net.server_arena, "enemy:attacker", server_actor.global_position + Vector2(40.0, 0.0)
	)
	auto_free(attacker)
	attacker.set_physics_process(false)
	return attacker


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


## The component diffs hp/will in its own `_process` and the actor draws the
## flash in its own. Run both now, with no frame between: the flash, shake and
## freeze spans are wall-clock, and a slow frame would outlast them. It does not
## advance a tween to its end; `_run_tween_out` does that.
func _observe(actor: Actor) -> void:
	actor.hit_feedback_component._process(0.0)
	actor._process(0.0)


## Steps `tween` to its end on its own clock, paused, so how long a frame took is
## not part of the answer, and says whether it got there within the bound. A
## `Tween.finished` that already fired never fires again, so awaiting it on a
## tween that ended before the case looked would wait out the case timeout. A
## tween that is gone counts as run out. No wall-clock wait, no retry.
func _run_tween_out(tween: Tween) -> bool:
	if tween == null or not tween.is_valid():
		return true
	tween.pause()
	for _step in _MAX_TWEEN_STEPS:
		if not tween.custom_step(_TWEEN_STEP_S):
			return true
	return false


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
