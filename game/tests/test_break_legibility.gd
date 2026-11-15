extends GdUnitTestSuite

# A break already moved real state — will resets, the square changes what it is
# doing, a broken hostile pays XP — and until this ticket none of that had a
# reading. The will bar shrinking and a 700ms ring were the whole account, and
# neither of them says *which* decision emptying the bar turned into.
#
# Two visuals answer that here, and they are deliberately different shapes. The
# banner is an announcement: it names the state and the verb once, for two
# seconds, and then it is gone. The marker is a status: it says "this body is
# still yielded" for as long as that is true, which is a lifetime no other
# telegraph visual has — every sibling frees itself on a fixed duration.
#
# Both hang off the *target's* `VerbTelegraphComponent`, like every other
# receiving-end channel, and both are driven by diffing a replicated field
# rather than by a signal at the resolution site (D-AUTH): a break resolves on
# the authority, and the banner has to be drawn on every peer.

## The exact line each break state must float, kept apart from
## `VerbTelegraphComponent`'s own templates so a reworded banner fails this
## suite instead of grading itself against its own mistake.
const _EXPECTED_BANNERS := {
	"yield": "Vaine yields",
	"flee": "Vaine flees",
	"extract": "Vaine flees",
	"betray": "Vaine betrays",
	"follow": "Vaine follows you",
}
## What the banner reads when the broken body has no persona to name.
const _ANONYMOUS_NAME := "NPC"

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
	_enemy.persona_name = "Vaine"
	_enemy.global_position = _player.global_position + Vector2(40.0, 0.0)


func after_test() -> void:
	EventSink.clear()
	HitStop.reset()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


## One test per break state, each tipped by the verb that produces it, mirroring
## `test_break_states.gd`'s one-test-per-verb naming rather than chaining every
## case into one function — gdUnit4 stops at the first failed assertion, so a
## table-shaped test would hide whether later rows still pass once an earlier
## one regresses.


func test_persuade_break_banner_reads_yield() -> void:
	_drive_break("persuade", -0.5)
	await _settle()
	_assert_banner("yield", "persuade")


func test_intimidate_low_hp_break_banner_reads_flee() -> void:
	_enemy.hp = _enemy.hp_max * 0.4
	_drive_break("intimidate", -0.5)
	await _settle()
	_assert_banner("flee", "intimidate")


## Extract and flee share a banner template on purpose — extract *is* flee,
## taken by a square that had something to give up on the way out — and the
## rumor line is what separates them (see
## `test_extract_banner_includes_the_rumors_own_text`).
func test_intimidate_with_a_rumor_break_banner_reads_extract() -> void:
	_enemy.rumors.assign([_rumor()])
	_drive_break("intimidate", -0.5)
	await _settle()
	_assert_banner("extract", "intimidate")


func test_deceive_break_banner_reads_betray() -> void:
	_drive_break("deceive", -0.5)
	await _settle()
	_assert_banner("betray", "deceive")


func test_soothe_break_banner_reads_follow() -> void:
	_drive_follow()
	await _settle()
	_assert_banner("follow", "soothe")


func test_extract_banner_includes_the_rumors_own_text() -> void:
	_enemy.rumors.assign([_rumor()])
	_drive_break("intimidate", -0.5)

	await _settle()

	assert_str(_enemy.will_break_state).is_equal("extract")
	var label := _banner_label(_EXPECTED_BANNERS["extract"])
	(
		assert_object(label)
		. override_failure_message("an extract floated no banner at all")
		. is_not_null()
	)
	(
		assert_str(label.text)
		. override_failure_message("what was extracted is the whole point of the extract branch")
		. contains(str(_rumor()["text"]))
	)
	(
		assert_object(_telegraph().active_break_marker())
		. override_failure_message("extract is a body leaving the room, same as flee and betray")
		. is_null()
	)


## `SocialResolution._break_will()`'s persuade branch extracts a rumor the same way
## `SocialResolution._break_into_flight()` does — "the acceptance criterion names both verbs,
## and only intimidate ever did" (see its own comment) — so a yield against a
## rumor-bearing target grows the same second banner line an extract does.
func test_persuade_yield_banner_includes_the_rumors_own_text() -> void:
	_enemy.rumors.assign([_rumor()])
	_drive_break("persuade", -0.5)

	await _settle()

	assert_str(_enemy.will_break_state).is_equal("yield")
	var label := _banner_label(_EXPECTED_BANNERS["yield"])
	(
		assert_object(label)
		. override_failure_message("a persuade yield with a rumor on hand floated no banner at all")
		. is_not_null()
	)
	(
		assert_str(label.text)
		. override_failure_message("a yield gives up a rumor the same as an extract does")
		. contains(str(_rumor()["text"]))
	)


## An anonymous body still gets a banner — the state is what the reading is
## about, and most bodies on a floor carry no persona.
func test_a_persona_less_body_still_announces_its_break() -> void:
	_enemy.persona_name = ""
	_drive_break("persuade", -0.5)

	await _settle()

	assert_object(_banner_label("%s yields" % _ANONYMOUS_NAME)).is_not_null()


## Most hostiles on a floor carry no persona at all (`persona_id: null` is the
## norm) but do carry a floor-document archetype — the ticket's own literal
## examples ("Husk flees", "Pikeman yields") name that, not a persona.
func test_a_persona_less_hostile_with_a_known_archetype_names_it_in_the_banner() -> void:
	_enemy.persona_name = ""
	_enemy.archetype = "husk"
	_drive_break("persuade", -0.5)

	await _settle()

	assert_object(_banner_label("Husk yields")).is_not_null()


## RFC 0018 A3 (#1080): an archetype slug reads as words, so "censer-bearer"
## shows as "Censer Bearer". This replaces the earlier hyphen-keeping reading,
## which an earlier ticket's example ("Censer-bearer follows you") had pinned.
func test_a_hyphenated_archetype_reads_as_words_in_the_banner() -> void:
	_enemy.persona_name = ""
	_enemy.archetype = "censer-bearer"
	_drive_break("persuade", -0.5)

	await _settle()

	assert_object(_banner_label("Censer Bearer yields")).is_not_null()


func test_persuade_yield_and_soothe_follow_spawn_a_persistent_break_marker() -> void:
	_drive_break("persuade", -0.5)
	await _settle()
	(
		assert_object(_telegraph().active_break_marker())
		. override_failure_message("a yielded body has to keep saying so, not say it once")
		. is_not_null()
	)
	TestSupport.assert_color(
		self,
		_telegraph().active_break_marker().color,
		_enemy.feedback_params.social_color("persuade"),
		"a yield marker reads in persuade's own colour"
	)

	await _rearm()
	_drive_follow()
	await _settle()
	(
		assert_object(_telegraph().active_break_marker())
		. override_failure_message("a follower is a standing state, same as a yield")
		. is_not_null()
	)
	TestSupport.assert_color(
		self,
		_telegraph().active_break_marker().color,
		_enemy.feedback_params.social_color("soothe"),
		"a follow marker reads in soothe's own colour"
	)


## Flee, extract and betray are all bodies on their way somewhere else. A
## standing marker on one would read as an affordance the player does not have.
func test_intimidate_flee_and_deceive_betray_spawn_no_marker() -> void:
	_enemy.hp = _enemy.hp_max * 0.4
	_drive_break("intimidate", -0.5)
	await _settle()
	assert_str(_enemy.will_break_state).is_equal("flee")
	assert_object(_telegraph().active_break_marker()).is_null()

	await _rearm()
	_drive_break("deceive", -0.5)
	await _settle()
	assert_str(_enemy.will_break_state).is_equal("betray")
	assert_object(_telegraph().active_break_marker()).is_null()


## The gap `_process()`'s rise-only diff misses: it only announces a break on a
## locally-observed *rise* in `will_break_until_ms`, so a peer whose
## `VerbTelegraphComponent` attaches after the break is already active (late
## join, reconnect on the listen-server topology) never sees a rise — nothing
## rises for it, ever. `_ready()` has to check for an already-active standing
## break on attach instead of only waiting on a diff that will never come.
func test_a_late_attaching_peer_sees_an_already_active_standing_break() -> void:
	var late_enemy: EnemySquare = auto_free(TestSupport.make_enemy("enemy:late"))
	late_enemy.persona_name = "Vaine"
	late_enemy.will_break_state = "yield"
	# A tick deadline: a bare fixture's clock reads 0 (`Arena.now_tick_of`).
	late_enemy.will_break_until_ms = 30000
	late_enemy.last_social_verb = "persuade"

	add_child(late_enemy)

	(
		assert_object(late_enemy.verb_telegraph_component.active_break_marker())
		. override_failure_message(
			"a peer attaching after the break was already active must still see the standing marker"
		)
		. is_not_null()
	)


## D-WALL: the standing-break predicate takes no deadline from its caller and
## answers from the body's own tick state alone — it ends when the clock reaches
## `will_break_until_ms`, however much or little wall time has passed.
func test_the_standing_break_ends_when_the_clock_reaches_its_deadline() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var body: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(arena, "enemy:clocked", Vector2(400.0, 0.0))
	)
	body.set_physics_process(false)
	var turns := arena.turn_controller
	turns.current_tick = 1000

	body.enter_break_state("yield", 700)

	assert_int(body.will_break_until_ms).is_equal(1700)
	assert_bool(body.is_standing_break_active()).is_true()
	turns.current_tick = 1699
	assert_bool(body.is_standing_break_active()).is_true()
	turns.current_tick = 1700
	(
		assert_bool(body.is_standing_break_active())
		. override_failure_message("the break must end on the tick its deadline names")
		. is_false()
	)


## The badge reads the body's own break on the run clock, so it frees on the
## tick the deadline names — even before the authority's own expiry sweep has
## cleared `will_break_state` (switched off here so only the clock can end it).
func test_the_break_marker_is_freed_once_the_break_expires() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	var body: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(arena, "enemy:clocked", Vector2(400.0, 0.0))
	)
	body.set_physics_process(false)
	body.verb_controller.set_physics_process(false)
	body.last_social_verb = "persuade"
	var turns := arena.turn_controller
	turns.current_tick = 1000
	body.enter_break_state("yield", 700)
	await _settle()
	assert_object(body.verb_telegraph_component.active_break_marker()).is_not_null()

	turns.current_tick = body.will_break_until_ms
	await _settle()

	assert_str(body.will_break_state).is_equal("yield")
	(
		assert_object(body.verb_telegraph_component.active_break_marker())
		. override_failure_message("the marker belongs to the break and does not outlive it")
		. is_null()
	)


## Nothing but the clock ends the badge: wall time passing while no decision
## commits leaves a yielded body yielded. Its own `SocialParams` is cut to a
## one-unit yield, so a wall-clock countdown seeded from it would already
## have run out by the time the suite looks again.
func test_the_break_marker_survives_wall_time_while_the_clock_stands_still() -> void:
	var params := _enemy.verb_controller.social_params.duplicate() as SocialParams
	params.yield_duration_ms = 1
	params.follow_duration_ms = 1
	_enemy.verb_controller.social_params = params
	_drive_break("persuade", -0.5)
	await _settle()
	assert_object(_telegraph().active_break_marker()).is_not_null()

	await get_tree().create_timer(0.05).timeout
	await _settle()

	(
		assert_object(_telegraph().active_break_marker())
		. override_failure_message("only the run clock ends a badge, never the wall")
		. is_not_null()
	)


## The stamp is what the banner's second line reads, so a rumor extracted by one
## break must not still be hanging off the body when an unrelated one lands.
func test_last_extracted_rumor_text_clears_on_a_non_extract_break() -> void:
	_enemy.rumors.assign([_rumor()])
	_drive_break("intimidate", -0.5)

	assert_str(_enemy.will_break_state).is_equal("extract")
	assert_str(_enemy.last_extracted_rumor_text).is_equal(str(_rumor()["text"]))

	await _rearm()
	_enemy.rumors.clear()
	_drive_break("persuade", -0.5)

	assert_str(_enemy.will_break_state).is_equal("yield")
	(
		assert_str(_enemy.last_extracted_rumor_text)
		. override_failure_message("a stale rumor line must not survive into a later break")
		. is_empty()
	)


## A spawned miniboss carries `persona_name` off the document (D-BRAVEST), so
## its break banner reads its name the same as any other named body.
func test_a_spawned_miniboss_break_banner_reads_its_documents_name() -> void:
	var miniboss: EnemySquare = (
		auto_free(TestSupport.make_enemy(FloorSpawner.miniboss_actor_id("event:5:0")))
		as EnemySquare
	)
	add_child(miniboss)
	miniboss.set_physics_process(false)
	miniboss.persona_name = "Halbrec"
	miniboss.will_max = 90.0
	miniboss.global_position = _player.global_position + Vector2(40.0, 0.0)

	_reset_caster()
	miniboss.disposition = -0.5
	miniboss.will = 1.0
	_player.verb_controller.resolve("persuade", {"target": miniboss})
	await _settle()

	assert_object(_banner_label("Halbrec yields")).is_not_null()


func _telegraph() -> VerbTelegraphComponent:
	return _enemy.verb_telegraph_component


func _assert_banner(state: String, verb: String) -> void:
	assert_str(_enemy.will_break_state).is_equal(state)
	var expected: String = _EXPECTED_BANNERS[state]
	var label := _banner_label(expected)
	(
		assert_object(label)
		. override_failure_message("a %s break floated no banner naming it" % state)
		. is_not_null()
	)
	TestSupport.assert_color(
		self,
		label.get_theme_color("font_color"),
		_enemy.feedback_params.social_color(verb),
		"a %s banner reads in %s's own colour" % [state, verb]
	)


## Matched by prefix rather than by equality: extract's banner carries the rumor
## on a second line, and every other state's is the whole text.
func _banner_label(expected: String) -> Label:
	for label in DamageNumbers.live_labels():
		if label.text.begins_with(expected):
			return label
	return null


## Leaves the target one point of will short of breaking, so a single resolve is
## what tips it.
func _drive_break(verb: String, disposition: float) -> void:
	_reset_caster()
	_enemy.disposition = disposition
	_enemy.will = 1.0
	_player.verb_controller.resolve(verb, {"target": _enemy})


## Soothe never spends will, so following is reached by grinding disposition up
## to the threshold rather than by one tipping resolve.
func _drive_follow() -> void:
	var threshold := _player.verb_controller.social_params.follow_disposition_threshold
	_enemy.disposition = 0.0
	var attempts := 0
	while _enemy.disposition < threshold and attempts < 40:
		_reset_caster()
		_player.verb_controller.resolve("soothe", {"target": _enemy})
		attempts += 1


## Back to an unbroken square, *and* the frames the telegraph component needs to
## notice the reset. The announcement fires on a deadline that rose, so a case
## that drove a 30s yield would silently swallow the next case's shorter 12s
## flee if the component never saw the deadline go back to zero in between —
## which is exactly what `EnemySquare._leave_break_state()` does in play.
func _rearm() -> void:
	_reset_caster()
	_enemy.hp = _enemy.hp_max
	_enemy.will = _enemy.will_max
	_enemy.disposition = -1.0
	_enemy.will_break_state = ""
	_enemy.will_break_until_ms = 0
	_enemy.dialogue_affordance_open = false
	_enemy.last_social_at_ms = 0
	_enemy.rumors.clear()
	DamageNumbers.clear()
	await _settle()


func _reset_caster() -> void:
	_player.mana_component.reset()
	_player.cooldowns.clear()


func _rumor() -> Dictionary:
	return {
		"id": "rumor:0:0",
		"about": "floor",
		"subject": "0",
		"text": "the warden keeps the third key",
	}


## Three frames, the same wait `test_social_rings.gd` uses: the telegraph
## component diffs its fields in its own `_process`, which runs after the
## actor's.
func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame
