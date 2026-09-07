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

var _arena: Arena
var _enemy: EnemySquare
var _hunter: EnemySquare
var _deaths: Array = []


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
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
	DamageNumbers.clear()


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

	var by_reference := _hunter_resolves(
		"strike", {"target": _enemy, "shape": Attack.SHAPE_SWING}
	)
	var by_path := _hunter_resolves("observe", {"target_path": _enemy.get_path()})

	(
		assert_str(by_reference)
		. override_failure_message("a strike landed on a corpse")
		. is_not_equal("success")
	)
	(
		assert_float(_enemy.hp)
		. override_failure_message("the corpse took damage")
		. is_equal_approx(hp_before, 0.001)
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
	assert_str(npc.persona_text).is_not_empty()

	npc.take_damage(_KILLING_BLOW, "player:1")
	await get_tree().process_frame

	(
		assert_bool(_has_floating_text(npc.persona_text))
		. override_failure_message("a persona died without saying its own line")
		. is_true()
	)


## The regression the `duration_ms` threading exists to close: `request_text()`
## takes its own fade span, and a `_display`/`_animate` that dropped it would
## silently run the last words on the hit-number's 600ms instead. Tuned to a
## span shorter than one frame rather than waited out, so the case reads the
## duration that was actually honoured rather than a real 400ms of wall clock.
func test_the_last_words_run_on_their_own_fade_span_not_the_hit_numbers() -> void:
	var npc := _spawn_persona_npc()
	npc.feedback_params.last_words_fade_ms = 1
	(
		assert_int(npc.feedback_params.number_fade_ms)
		. override_failure_message("the two spans have to differ for this case to mean anything")
		. is_not_equal(1)
	)

	npc.take_damage(_KILLING_BLOW, "player:1")
	await get_tree().process_frame

	assert_bool(_has_floating_text(npc.persona_text)).is_true()

	await get_tree().process_frame
	await get_tree().process_frame

	(
		assert_bool(_has_floating_text(npc.persona_text))
		. override_failure_message("the last words ran on a span that was not their own")
		. is_false()
	)


## An anonymous body has no line to leave behind, so its death is the ordinary
## hit number and nothing else. The gate is `persona_text`, not the class.
func test_a_killed_anonymous_enemy_gets_no_last_words_text() -> void:
	assert_str(_enemy.persona_text).is_empty()
	# What the number reports is the drop that actually landed, which a killing
	# blow clamps to whatever HP the body had left -- not the amount swung.
	var expected := "%d" % roundi(_enemy.hp)

	_enemy.take_damage(_KILLING_BLOW, "player:1")
	await get_tree().process_frame

	(
		assert_int(DamageNumbers.live_count())
		. override_failure_message("an anonymous death owes exactly one number and no line")
		. is_equal(1)
	)
	(
		assert_str(DamageNumbers.live_labels()[0].text)
		. override_failure_message("the one label was not the hit number")
		. is_equal(expected)
	)


func _record_death(payload: Dictionary) -> void:
	_deaths.append(payload)


## Spawned into an arena that holds no `EnemySquare` within aggro range of it,
## so nothing intimidates the body mid-case and puts a second floating number on
## screen. The two fixture enemies are removed rather than never built: every
## other case needs them.
func _spawn_persona_npc() -> NPCSquare:
	_arena.actors.remove_child(_enemy)
	_arena.actors.remove_child(_hunter)
	return auto_free(
		TestSupport.add_npc_to_arena(
			_arena,
			"npc:%s" % _PERSONA_ID,
			Vector2.ZERO,
			TestSupport.make_persona(_PERSONA_ID, "Oreni")
		)
	)


## `Arena._dying_non_players` carries one wall-clock deadline per corpse, the
## same back-datable convention `test_death_and_decay.gd._finish_death()` uses on
## the player beat's own deadline -- so the fade is asserted rather than waited
## out. `physics_frame` fires immediately *before* the step, so awaiting it once
## resumes ahead of `Arena._physics_process`; the second await carries the whole
## frame, deferred frees included.
func _finish_fade() -> void:
	for entry: Dictionary in _arena._dying_non_players:
		entry["deadline_ms"] = Time.get_ticks_msec() - 1
	await get_tree().physics_frame
	await get_tree().process_frame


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
	for label in DamageNumbers.live_labels():
		if label.text == text:
			return true
	return false


## The Event's `outcome`, which is all these cases read off a resolution.
func _hunter_resolves(verb: String, aim: Dictionary) -> String:
	var event: Dictionary = _hunter.verb_controller.resolve(verb, aim)
	return String(event["outcome"])
