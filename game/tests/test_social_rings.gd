extends GdUnitTestSuite

# A social verb spends the same attention a strike does and, until this ticket,
# looked like nothing at all. The ring is that spend made visible: it runs from
# where the caster stood to the body it was aimed at, in the will hue (RFC 0018 H4) with the
# verb's own mark inside it, for exactly that verb's ring duration in `FeedbackParams`.
#
# The ring belongs to the *target*, like every other receiving-end channel — the
# breadcrumb `VerbController._stamp_social()` writes lands on the body that was
# talked at, so the component that draws it is that body's.
#
# R4 is the line this suite polices: a verb the gate refused draws nothing at
# all. The ring is stamped only inside `_apply()`'s social branch, which
# `resolve()` never reaches on a gate failure, so "no ring on a gate failure"
# holds by construction rather than by a conditional somebody has to remember.

const _SOCIAL_VERBS := ["persuade", "intimidate", "deceive", "soothe"]
## Float slack on a ring progress read back out of its radius.
const _PROGRESS_EPSILON := 0.0001

var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	HitStop.reset()
	DamageNumbers.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy("enemy:test")) as EnemySquare
	add_child(_enemy)
	_enemy.set_physics_process(false)
	_enemy.global_position = _player.global_position + Vector2(40.0, 0.0)


func after_test() -> void:
	EventSink.clear()
	HitStop.reset()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_every_social_ring_is_the_will_hue_and_carries_its_verbs_mark() -> void:
	var plans: Array = []
	for verb: String in _SOCIAL_VERBS:
		_reset_caster()
		_reset_target()
		_player.verb_controller.resolve(verb, {"target": _enemy})

		_observe()

		var ring := _telegraph().active_social_ring()
		(
			assert_object(ring)
			. override_failure_message("%s left no ring on the body it was aimed at" % verb)
			. is_not_null()
		)
		assert_str(ring.verb).is_equal(verb)
		TestSupport.assert_color(
			self, ring.color, UITokens.POOL_WILL, "%s rings in the will hue" % verb
		)
		assert_bool(VerbMark.can_draw(verb)).is_true()
		# No owner, so the centre is `from` whatever the clock reads and the plan can be compared.
		ring.owner_actor = null
		var ops := ring.mark_ops()
		assert_bool(ops.is_empty()).is_false()
		var origin: Vector2 = ring.from - Vector2.ONE * SocialRing.MARK_PX * 0.5
		assert_array(ops).is_equal(
			VerbMark.plan(MarkCatalog.strokes_for(verb), origin, float(SocialRing.MARK_PX))
		)
		plans.append(str(ops))
		ring.queue_free()
	for i in plans.size():
		for j in range(i + 1, plans.size()):
			assert_str(plans[i]).is_not_equal(plans[j])


## The collapsing ring closes from 28 px to 1 px at full alpha. The mark rides the ring while the
## ring can hold it, and is hidden once the ring is too small.
func test_the_collapsing_rings_mark_hides_once_the_ring_is_too_small() -> void:
	_player.verb_controller.resolve("persuade", {"target": _enemy})
	_observe()
	var ring := _telegraph().active_social_ring()
	assert_object(ring).is_not_null()
	assert_bool(ring.collapsing).is_true()

	ring.spawned_at_ms = Time.get_ticks_msec() - int(float(ring.duration_ms) * 0.2)
	assert_float(ring.ring_state()["radius"]).is_greater_equal(SocialRing.MARK_FIT_RADIUS_PX)
	assert_bool(ring.mark_ops().is_empty()).is_false()

	ring.spawned_at_ms = Time.get_ticks_msec() - int(float(ring.duration_ms) * 0.8)
	assert_float(ring.ring_state()["radius"]).is_less(SocialRing.MARK_FIT_RADIUS_PX)
	assert_bool(ring.mark_ops().is_empty()).is_true()


## The dissipating ring never drops below 28 px, so its mark is drawn throughout, in the same
## faded colour as the arc.
func test_the_dissipating_rings_mark_is_drawn_throughout_in_the_faded_colour() -> void:
	var ring: SocialRing = auto_free(SocialRing.new())
	ring.verb = "persuade"
	ring.color = UITokens.POOL_WILL
	ring.collapsing = false
	ring.duration_ms = 1000
	add_child(ring)
	ring.spawned_at_ms = Time.get_ticks_msec() - 900

	assert_bool(ring.mark_ops().is_empty()).is_false()
	# Each read takes the clock afresh, so the state's own progress comes back out
	# of its radius and has to sit between a read on either side of it.
	var before := ring.progress()
	var state := ring.ring_state()
	var after := ring.progress()
	assert_float(state["radius"]).is_greater_equal(SocialRing.START_RADIUS_PX)
	var elapsed := inverse_lerp(
		SocialRing.START_RADIUS_PX, SocialRing.DISSIPATE_RADIUS_PX, float(state["radius"])
	)
	assert_float(elapsed).is_between(before - _PROGRESS_EPSILON, after + _PROGRESS_EPSILON)
	var faded: Color = state["color"]
	assert_float(faded.a).is_equal_approx(ring.color.a * (1.0 - elapsed), 0.001)
	assert_float(faded.a).is_less(1.0)
	TestSupport.assert_color(self, faded, UITokens.POOL_WILL, "the fade keeps the will hue")


func test_a_successful_social_verb_collapses_the_ring_onto_the_target() -> void:
	_player.verb_controller.resolve("persuade", {"target": _enemy})

	_observe()

	var ring := _telegraph().active_social_ring()
	assert_object(ring).is_not_null()
	(
		assert_bool(ring.collapsing)
		. override_failure_message("a landed social verb closes on the body, it does not dissipate")
		. is_true()
	)

	assert_int(ring.until_ms - ring.spawned_at_ms).is_equal(_duration_ms("persuade"))
	assert_object(_telegraph().active_social_ring()).is_same(ring)

	# The deadline back-dated rather than waited out; the component then drops
	# its reference to the freed ring.
	ring.until_ms = Time.get_ticks_msec() - 1
	await get_tree().process_frame
	await get_tree().process_frame
	_observe()

	(
		assert_object(_telegraph().active_social_ring())
		. override_failure_message("the ring lives for the verb's own ring duration, not longer")
		. is_null()
	)


## R4, as a test rather than as a promise: a refused verb is not a quieter
## version of a landed one, it is nothing at all. The breadcrumb is asserted
## alongside the ring because the breadcrumb is *why* there is no ring — nothing
## downstream has to know about the gate.
func test_a_gated_social_failure_draws_no_ring() -> void:
	_starve_caster()
	var event: Dictionary = _player.verb_controller.resolve("persuade", {"target": _enemy})
	assert_str(event["outcome"]).is_equal("fail")

	_observe()

	(
		assert_object(_telegraph().active_social_ring())
		. override_failure_message("a verb the gate refused must draw nothing")
		. is_null()
	)
	(
		assert_int(_enemy.last_social_at_ms)
		. override_failure_message("the breadcrumb is stamped past the gate or not at all")
		. is_equal(0)
	)


## The visual-layer half of the R5 case. The canonical copy — outcome, contract
## validity, and the single sink entry — lives in
## `test_verb_authority_and_events.gd`, which already owns
## `test_insufficient_mana_still_emits_a_failure`; this one asserts only that
## the reason the flash reads is the reason the gate actually failed on, and
## that neither the ring nor the breadcrumb followed it.
func test_a_mana_gated_social_press_reports_mana_and_keeps_the_fail_outcome() -> void:
	_starve_caster()
	var spec := _player.verb_controller.verb_params.get_spec("persuade")
	var reason: String = _player.verb_controller._gate_fail_reason("persuade", spec, _enemy)
	(
		assert_str(reason)
		. override_failure_message("an in-range, off-cooldown, unstaggered caster fails on mana")
		. is_equal("mana")
	)

	var event: Dictionary = _player.verb_controller.resolve("persuade", {"target": _enemy})
	(
		assert_str(event["outcome"])
		. override_failure_message("the reason query must never widen the contract's outcome enum")
		. is_equal("fail")
	)

	_observe()

	assert_object(_telegraph().active_social_ring()).is_null()
	assert_int(_enemy.last_social_at_ms).is_equal(0)


## R6, pinned rather than left as a comment. `SocialRing` carries a
## dissipate-on-fail branch for the will-break/resistance ticket that will make a
## post-gate social failure reachable; today `SocialResolution.resolve()` cannot
## return anything but "success" against a non-null target, so that branch is
## deliberately dead code rather than a bug to chase down here.
func test_dissipate_branch_is_reachable_only_by_a_post_gate_fail_today() -> void:
	for verb: String in _SOCIAL_VERBS:
		_reset_caster()
		_reset_target()
		var outcome: String = SocialResolution.resolve(
			_player,
			_player.verb_controller.social_params,
			verb,
			_player.verb_controller.verb_params.get_spec(verb),
			_enemy
		)
		(
			assert_str(outcome)
			. override_failure_message(
				"%s has no post-gate failure today, so no ring can dissipate yet" % verb
			)
			. is_equal("success")
		)


## The third channel separation, alongside the strike/social split
## `test_hit_feedback.gd` already polices: a social verb draws a ring and
## flashes the will bar, and reaches neither the body flash nor the strike arc.
func test_social_ring_channel_is_independent_of_the_strike_and_will_hit_channels() -> void:
	# Persuade scales by `1.0 + disposition`, so against the fully hostile square
	# `make_enemy()` builds it lands for exactly zero — and a will bar that never
	# moved cannot flash. Neutral is the disposition where this case has a will
	# hit to be independent *of*.
	_enemy.disposition = 0.0
	var before_ms := Time.get_ticks_msec()
	_player.verb_controller.resolve("persuade", {"target": _enemy})

	_observe()

	(
		assert_object(_telegraph().active_social_ring())
		. override_failure_message("a landed persuade draws its ring")
		. is_not_null()
	)
	(
		assert_int(_enemy.hit_feedback_component._will_flash_until_ms)
		. override_failure_message("a landed persuade still flashes the will bar it emptied")
		. is_greater_equal(before_ms + _enemy.feedback_params.will.flash_ms)
	)
	(
		assert_int(_enemy.hit_feedback_component._flash_until_ms)
		. override_failure_message("a social verb must never whiten the body (R4)")
		. is_equal(0)
	)
	(
		assert_object(_telegraph().active_strike_arc())
		. override_failure_message("a social verb must never draw a swing's reach")
		. is_null()
	)


## Read off `FeedbackParams` rather than pinned to a literal, so retuning a
## verb's ring there moves the drawn ring with it. A presentation span, not a
## balance column: D-WINDOW took `window_ms` off `VerbSpec`.
func test_each_rings_duration_matches_feedback_params() -> void:
	for verb: String in _SOCIAL_VERBS:
		_reset_caster()
		_reset_target()
		_player.verb_controller.resolve(verb, {"target": _enemy})

		_observe()

		var ring := _telegraph().active_social_ring()
		assert_object(ring).is_not_null()
		(
			assert_int(ring.duration_ms)
			. override_failure_message(
				"%s's ring has to last exactly %s's ring duration" % [verb, verb]
			)
			. is_equal(_duration_ms(verb))
		)


func _telegraph() -> VerbTelegraphComponent:
	return _enemy.verb_telegraph_component


func _duration_ms(verb: String) -> int:
	return _enemy.feedback_params.social_ring_duration_ms(verb)


func _reset_caster() -> void:
	_player.mana_component.reset()
	_player.cooldowns.clear()


## Will and disposition go back to where they started so a verb that emptied the
## bar on the previous pass cannot leave the next one resolving against a broken
## square instead of a fresh one.
func _reset_target() -> void:
	_enemy.will = _enemy.will_max
	_enemy.disposition = -1.0
	_enemy.will_break_state = ""
	_enemy.will_break_until_ms = 0
	_enemy.last_social_at_ms = 0
	# Two resolves can share a millisecond with no frame between them, and a
	# stamp equal to the last one seen spawns no ring.
	_telegraph()._prev_social_at_ms = 0


## Since B4 an empty pool buys a roll rather than a refusal, so "starved" has to
## mean a roll that cannot land — otherwise these cases would be asserting that a
## verb which actually resolved drew nothing.
func _starve_caster() -> void:
	_player.cooldowns.clear()
	TestSupport.force_red_failure(_player)


## The telegraph and the feedback component diff the body's breadcrumbs in their
## own `_process`. Run both now, with no frame between: the ring and the flash
## are wall-clock spans, and a slow frame would outlast them.
func _observe() -> void:
	_telegraph()._process(0.0)
	_enemy.hit_feedback_component._process(0.0)


## A ring for a verb with no mark of its own draws the ring alone, never a fallback mark.
func test_a_ring_with_no_verb_has_no_mark() -> void:
	var ring: SocialRing = auto_free(SocialRing.new())
	ring.verb = ""
	ring.collapsing = false
	ring.duration_ms = 1000
	add_child(ring)
	assert_bool(ring.mark_ops().is_empty()).is_true()
