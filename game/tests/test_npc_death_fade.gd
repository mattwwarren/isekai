extends GdUnitTestSuite

# The non-player half of the death rule (#90). `test_death_beat.gd` owns the
# player's corpse -- inert for the length of the delay, then warped home -- and
# this suite owns everything else that falls: an enemy or an NPC leaves the
# target set on the killing blow and its node is freed once the fade has run,
# rather than standing in the room at zero HP being swung at forever.
#
# Kept apart from `test_death_and_decay.gd`, which owns the corpse ledger and
# the decay debt a *player* death opens. Nothing here has a debt.

## Far past any fixture's `hp_max`, so a single call is always the killing blow.
const _KILLING_BLOW := 999.0
## The one persona these cases kill. Spelled once so the id an assertion expects
## and the id the fixture mints cannot drift.
const _PERSONA_ID := "persona:9:0"
## Comfortably past `EnemyParams.aggro_range` (320px), so the fixture's enemies
## never notice the body a case is about to kill.
const _AWAY_FROM_THE_ENEMIES := Vector2(2000.0, 0.0)
## Long enough for a one-millisecond fade to have finished several times over,
## short enough that a 400ms one cannot have started to run out.
const _BETWEEN_THE_TWO_SPANS_S := 0.05
## How many alpha readings the fade case takes. Three is the fewest that can
## show a direction rather than a drop.
const _FADE_SAMPLES := 3
## How far the fade is hand-stepped between two readings, as a share of its span.
const _FADE_SAMPLE_STEP := 0.1

var _arena: Arena
var _enemy: EnemySquare
var _hunter: EnemySquare
var _deaths: Array = []
## `DamageNumbers` is an autoload and its `feedback_params` is one duplicated
## copy for the whole run, so a case that retunes a span has to hand back what
## it found or every suite after it inherits the tuning.
var _number_fade_ms := 0


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	_number_fade_ms = DamageNumbers.feedback_params.number_fade_ms
	_deaths = []
	# A plain method rather than a lambda, so `after_test` disconnects exactly
	# what this connected: `EventSink` is an autoload and outlives the suite.
	EventSink.death_submitted.connect(_record_death)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_enemy = auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:doomed", Vector2.ZERO))
	# Inside strike reach of the doomed square, so the target search has
	# something to return before the killing blow and something to stop
	# returning after it. Another `EnemySquare` rather than a player:
	# `_nearest_opponent_at()` refuses its own kind, so the fixture cannot
	# start a fight of its own while a case is awaiting frames.
	_hunter = auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:hunter", Vector2(30.0, 0.0)))


func after_test() -> void:
	EventSink.death_submitted.disconnect(_record_death)
	EventSink.clear()
	DamageNumbers.feedback_params.number_fade_ms = _number_fade_ms
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


## The rule the whole ticket rests on, pinned directly before the behaviours
## below are pinned through it. A corpse that still answers a target search is a
## corpse the room keeps crowding around.
func test_a_killed_enemy_is_not_targetable_immediately() -> void:
	var reach: float = _hunter.verb_controller.verb_params.strike.range
	(
		assert_bool(_enemy.is_targetable())
		. override_failure_message("a living enemy has to be targetable")
		. is_true()
	)
	(
		assert_bool(_hunter.nearest_peer_in_range(reach) == _enemy)
		. override_failure_message("the fixture never had the enemy in range to begin with")
		. is_true()
	)

	_enemy.take_damage(_KILLING_BLOW, "player:1")

	(
		assert_bool(_enemy.is_targetable())
		. override_failure_message("a dead enemy stayed in the target set")
		. is_false()
	)
	(
		assert_array(_hunter.peers())
		. override_failure_message("a corpse was still returned as a peer")
		. not_contains([_enemy])
	)
	(
		assert_bool(_hunter.nearest_peer_in_range(reach) == _enemy)
		. override_failure_message("a dead enemy was still returned by the target search")
		. is_false()
	)


## Both aim shapes, against a non-player body: `VerbController._target_for()`
## reads `is_targetable()` for a target handed over by reference *and* for one
## named by path, so the base-class rule covers an enemy with no per-class code.
func test_a_killed_enemys_target_search_and_stale_reference_are_refused() -> void:
	_enemy.take_damage(_KILLING_BLOW, "player:1")
	var hp_before := _enemy.hp

	var by_reference := _hunter_resolves("strike", {"target": _enemy, "shape": Attack.SHAPE_SWING})
	var by_path := _hunter_resolves("observe", {"target_path": _enemy.get_path()})

	assert_str(by_reference).override_failure_message("a strike landed on a corpse").is_not_equal(
		"success"
	)
	assert_float(_enemy.hp).override_failure_message("the corpse took damage").is_equal_approx(
		hp_before, 0.001
	)
	(
		assert_str(by_path)
		. override_failure_message("an observe resolved against a corpse by path")
		. is_not_equal("success")
	)
	(
		assert_bool(_enemy.is_observed_by(_hunter.actor_id))
		. override_failure_message("an attention line landed on a corpse")
		. is_false()
	)


## The acceptance criterion, in its literal wording: still in `Actors` for the
## length of the fade -- which is what gives the killing blow's own hit feedback
## a body to play on -- and gone from it afterwards.
func test_a_killed_enemy_stays_in_the_tree_until_the_fade_elapses_then_frees() -> void:
	_enemy.take_damage(_KILLING_BLOW, "player:1")

	(
		assert_bool(is_instance_valid(_enemy))
		. override_failure_message("the corpse was freed before the fade had run")
		. is_true()
	)
	(
		assert_array(_actor_ids())
		. override_failure_message("the corpse left `Actors` before the fade had run")
		. contains(["enemy:doomed"])
	)

	await _finish_fade()

	(
		assert_bool(is_instance_valid(_enemy))
		. override_failure_message("the corpse outlived its own fade")
		. is_false()
	)
	(
		assert_array(_actor_ids())
		. override_failure_message("the corpse was still under `Actors` after the fade")
		. not_contains(["enemy:doomed"])
	)


## #459: a corpse that stays solid for its fade blocks bodies for as long as the
## *render* clock takes to run 400ms, which is twice as many frames at 60 fps as
## at 30, and a run's route then depended on the frame rate (D-WALL). A killed
## non-player stops being an obstacle on the killing blow itself.
func test_a_killed_enemy_stops_blocking_bodies_on_the_killing_blow() -> void:
	await TestSupport.advance_one_physics_frame(self)
	(
		assert_bool(_hunter_blocked_by_enemy())
		. override_failure_message("the fixture's living enemy never blocked the hunter")
		. is_true()
	)

	_enemy.take_damage(_KILLING_BLOW, "player:1")

	assert_float(_enemy.death_fade_elapsed_ms).is_equal(0.0)
	(
		assert_int(_enemy.collision_layer)
		. override_failure_message("the corpse kept its collision layer past the killing blow")
		. is_equal(0)
	)
	await TestSupport.advance_one_physics_frame(self)
	(
		assert_bool(_hunter_blocked_by_enemy())
		. override_failure_message("a body still collided with the corpse")
		. is_false()
	)


## Where the fade clock stands has no say in whether the corpse blocks: at its
## start and just short of its end the answer is the same, so a frame rate that
## runs the fade faster or slower cannot change a walk.
func test_a_corpse_blocks_nothing_wherever_its_fade_clock_stands() -> void:
	_enemy.take_damage(_KILLING_BLOW, "player:1")
	# This case sets the fade clock itself; a slow frame must not also run it.
	_enemy.set_process(false)

	for elapsed_ms: float in [0.0, _enemy.death_fade_ms() * 0.75]:
		_enemy.death_fade_elapsed_ms = elapsed_ms
		await TestSupport.advance_one_physics_frame(self)
		(
			assert_bool(is_instance_valid(_enemy))
			. override_failure_message("the corpse was freed before its fade ran out")
			. is_true()
		)
		(
			assert_int(_enemy.collision_layer)
			. override_failure_message("the corpse is solid at fade %.0fms" % elapsed_ms)
			. is_equal(0)
		)
		(
			assert_bool(_hunter_blocked_by_enemy())
			. override_failure_message(
				"a body collided with the corpse at fade %.0fms" % elapsed_ms
			)
			. is_false()
		)


## A client receives the hp drop and runs the same local frame clock, but it is
## not the authority that handled the death and therefore never gets the
## authority's `_dying_non_players` append. The local sweep must discover that
## replicated corpse itself and free it when its own drawn fade has finished.
func test_a_non_authority_arena_frees_a_replicated_dead_enemy_after_its_fade() -> void:
	_arena.set_multiplayer_authority(2)
	_enemy.take_damage(_KILLING_BLOW, "server:1")
	(
		assert_bool(_arena.game_over._dying_non_players.has(_enemy))
		. override_failure_message("a client ran the authority's death for a replicated corpse")
		. is_false()
	)

	_enemy.death_fade_elapsed_ms = _enemy.death_fade_ms()
	await get_tree().physics_frame
	await get_tree().process_frame

	(
		assert_bool(is_instance_valid(_enemy))
		. override_failure_message("a client-side corpse remained after its local fade")
		. is_false()
	)


## What "fade" has to mean to be worth the name: the body is *drawn* leaving,
## not held at full strength and then cut. An operator capture of the first
## implementation found the square fully drawn on one frame and gone two frames
## later with nothing in between, because the deadline held the free back while
## nothing at all animated the body -- so this case reads the alpha itself
## rather than only the far end of the span.
func test_a_killed_enemys_body_fades_out_before_it_is_freed() -> void:
	(
		assert_float(_enemy.modulate.a)
		. override_failure_message("a living enemy has to be drawn at full strength")
		. is_equal_approx(1.0, 0.001)
	)

	# Resumed from `process_frame`, so the next one has a whole idle step behind it.
	await get_tree().process_frame
	_enemy.take_damage(_KILLING_BLOW, "player:1")
	var alphas := await _fade_alphas()

	for index: int in range(1, alphas.size()):
		(
			assert_float(alphas[index])
			. override_failure_message(
				(
					"the corpse's alpha did not fall between readings %d and %d: %s"
					% [index - 1, index, str(alphas)]
				)
			)
			. is_less(alphas[index - 1])
		)
	(
		assert_float(alphas[alphas.size() - 1])
		. override_failure_message("the corpse was gone before its span had run: %s" % str(alphas))
		. is_greater(0.0)
	)
	(
		assert_bool(is_instance_valid(_enemy))
		. override_failure_message("the corpse was freed while it was still fading")
		. is_true()
	)


## The ordering the ticket calls out: C4's `death` link frame is what tells the
## oracle it owes this floor a replacement persona, and a free that ran first
## would take the `actor_id` the frame is built from with it.
func test_a_killed_npc_death_still_emits_the_c4_death_link_before_any_free() -> void:
	var npc := _spawn_persona_npc()

	npc.take_damage(_KILLING_BLOW, "player:1")

	(
		assert_int(_deaths.size())
		. override_failure_message("the C4 death never reached the link")
		. is_equal(1)
	)
	assert_str(str(_deaths[0]["actor"])).is_equal("npc:%s" % _PERSONA_ID)
	assert_bool(is_instance_valid(npc)).is_true()

	await _finish_fade()

	(
		assert_bool(is_instance_valid(npc))
		. override_failure_message("the corpse outlived its own fade")
		. is_false()
	)
	(
		assert_int(_deaths.size())
		. override_failure_message("the free reported the same death a second time")
		. is_equal(1)
	)


## The fade is the only moment a player will ever read a persona's own line, so
## the death puts it on screen. Driven through the replicated breadcrumb rather
## than called directly, which is what makes it fire on every peer.
func test_a_killed_npc_with_persona_text_shows_last_words_for_the_fade_duration() -> void:
	var npc := _spawn_persona_npc()
	var line := npc.persona_text
	assert_str(line).is_not_empty()

	npc.take_damage(_KILLING_BLOW, "player:1")
	npc.hit_feedback_component._process(0.0)

	(
		assert_bool(_has_floating_text(line))
		. override_failure_message("a persona died without saying its own line")
		. is_true()
	)


## The regression the `duration_ms` threading exists to close. Both labels a
## death throws off are claimed out of one pool in one frame, and the only thing
## that separates them afterwards is the span each was handed -- so the hit
## number's is cut to a millisecond and the last words are left on their own
## 400ms. An `_animate()` that read the pool's `number_fade_ms` instead of the
## span `request_text()` was given would retire the two together.
func test_the_last_words_run_on_their_own_fade_span_not_the_hit_numbers() -> void:
	DamageNumbers.feedback_params.number_fade_ms = 1
	var npc := _spawn_persona_npc()
	(
		assert_int(npc.feedback_params.last_words_fade_ms)
		. override_failure_message("the two spans have to differ for this case to mean anything")
		. is_greater(1)
	)

	var line := npc.persona_text
	npc.take_damage(_KILLING_BLOW, "player:1")
	npc.hit_feedback_component._process(0.0)
	_step_the_numbers(_BETWEEN_THE_TWO_SPANS_S)

	(
		assert_bool(_has_floating_text(line))
		. override_failure_message("the last words were retired on the hit number's span")
		. is_true()
	)
	(
		assert_int(DamageNumbers.live_count())
		. override_failure_message("the hit number outlived the one-millisecond span it was given")
		. is_equal(1)
	)


## An anonymous body has no line to leave behind, so its death is the ordinary
## hit number and nothing else. The gate is `persona_text`, not the class.
func test_a_killed_anonymous_enemy_gets_no_last_words_text() -> void:
	assert_str(_enemy.persona_text).is_empty()
	# What the number reports is the drop that actually landed, which a killing
	# blow clamps to whatever HP the body had left -- not the amount swung.
	var expected := "%d" % roundi(_enemy.hp)

	_enemy.take_damage(_KILLING_BLOW, "player:1")
	_enemy.hit_feedback_component._process(0.0)

	(
		assert_array(LedgerSupport.floating_texts())
		. override_failure_message("an anonymous death owes exactly one number and no line")
		. is_equal([expected])
	)


## Whether the hunter, stepping straight through the doomed enemy's spot, would
## hit something. `test_only`, so nothing moves.
func _hunter_blocked_by_enemy() -> bool:
	var through := _enemy.global_position - _hunter.global_position
	return _hunter.move_and_collide(through * 2.0, true) != null


func _record_death(payload: Dictionary) -> void:
	_deaths.append(payload)


## Stood well outside `EnemyParams.aggro_range` of the two fixture enemies, so
## neither notices it and puts a will hit -- and a second floating label -- on it
## while a case is awaiting frames. Placed rather than detaching the enemies: a
## body removed from the tree is freed on the *next* frame, which is after the
## suite's own orphan check has already counted it and its whole subtree.
func _spawn_persona_npc() -> NPCSquare:
	return auto_free(
		TestSupport.add_npc_to_arena(
			_arena,
			"npc:%s" % _PERSONA_ID,
			_AWAY_FROM_THE_ENEMIES,
			TestSupport.make_persona(_PERSONA_ID, "Oreni")
		)
	)


## Runs every live number's tween forward by `seconds` of its own time, however
## long a frame takes. Over a copy: a tween that ends retires its label.
func _step_the_numbers(seconds: float) -> void:
	for label: Label in DamageNumbers.live_labels().duplicate():
		var tween: Tween = DamageNumbers._tweens[label.get_instance_id()]
		tween.pause()
		tween.custom_step(seconds)


## Each corpse carries its own fade counter, advanced by the frame clock and
## freed against by `GameOverFlow._sweep_finished_fades` -- so putting it past its span
## is the same back-datable convention `test_death_and_decay.gd._finish_death()`
## uses on the player beat's deadline, and the fade is asserted rather than
## waited out. `physics_frame` fires immediately *before* the step, so awaiting
## it once resumes ahead of `Arena._physics_process`; the second await carries
## the whole frame, deferred frees included.
func _finish_fade() -> void:
	for actor: Actor in _arena.game_over._dying_non_players:
		actor.death_fade_elapsed_ms = actor.death_fade_ms()
	await get_tree().physics_frame
	await get_tree().process_frame


## `_FADE_SAMPLES` readings of the dying square's alpha. The first follows one
## real frame, which proves the engine's loop drives the fade; the rest are
## hand-stepped, so a long frame cannot run the span out between two of them.
func _fade_alphas() -> Array[float]:
	await get_tree().process_frame
	var alphas: Array[float] = [_enemy.modulate.a]
	assert_float(alphas[0]).override_failure_message("a frame did not fade the corpse").is_less(1.0)
	_enemy.set_process(false)
	for _sample: int in _FADE_SAMPLES - 1:
		_enemy._advance_death_fade(_enemy.death_fade_ms() * _FADE_SAMPLE_STEP / 1000.0)
		alphas.append(_enemy.modulate.a)
	return alphas


## Read by id rather than by node reference: half these assertions run after the
## body they are about has been freed, and a freed reference is not a thing an
## array assertion may be handed.
func _actor_ids() -> Array:
	var ids: Array = []
	for child in _arena.actors.get_children():
		if child is Actor:
			ids.append((child as Actor).actor_id)
	return ids


func _has_floating_text(text: String) -> bool:
	return LedgerSupport.floating_texts().has(text)


## The Event's `outcome`, which is all these cases read off a resolution.
func _hunter_resolves(verb: String, aim: Dictionary) -> String:
	var event: Dictionary = _hunter.verb_controller.resolve(verb, aim)
	return String(event["outcome"])
