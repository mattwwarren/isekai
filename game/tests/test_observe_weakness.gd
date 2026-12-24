extends GdUnitTestSuite

# Observe reveals a body's weakness (RFC 0012 B5, D-TYPE). While a reveal is
# running, the observer's own screen carries one word over the body, the damage
# type it is weakest to, and never the resistance figure behind it. The word is
# derived on each peer from the replicated `resist` through `Attack.weakness_of`,
# the same multiplier a typed strike reads, so what is shown is what B4 pays out
# on. These cases are the authority's and the local client's logic; the same word
# on a remote peer, a host and a late joiner is `test_networking_weakness.gd`.
#
# The real `observe` verb drives every case that needs a reveal, so the window is
# the one the verb stamps. The default arena's turn clock is off, which leaves the
# verb ungated.

## Inside observe's reach of the player at the origin, and off the axes so the
## position the readout reports cannot be read as a default.
const ENEMY_AT := Vector2(120.0, 40.0)
const HUSK_ID := "enemy:husk"

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare
var _readout: WeaknessReadout


func before_test() -> void:
	EventSink.clear()


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_an_observed_body_with_a_weakness_shows_its_type_as_a_word() -> void:
	_build_scene({"heat": -0.5})

	_observe()

	var words := _readout.visible_words()
	assert_array(words).has_size(1)
	assert_str(words[0]["word"]).is_equal("heat")
	assert_str(WeaknessReadout.text_for(words[0]["word"])).is_equal("weak to heat")


func test_visible_words_at_is_the_observed_bodys_global_position() -> void:
	_build_scene({"heat": -0.5})

	_observe()

	var word: Dictionary = _readout.visible_words()[0]
	assert_str(word["actor_id"]).is_equal(_enemy.actor_id)
	assert_vector(word["at"]).is_equal(_enemy.global_position)
	assert_vector(_enemy.global_position).is_not_equal(Vector2.ZERO)


## One word in, one word out: the figure never reaches the readout, so a deeper
## weakness reads the same as a shallow one.
func test_the_readout_text_contains_no_digit_and_no_resistance_figure() -> void:
	_build_scene({})
	var digits := RegEx.create_from_string("[0-9]")
	var texts: Array[String] = []

	for figure: float in [-0.25, -0.5, -1.0]:
		_enemy.resist = {"heat": figure}
		# One scene for the three figures, so the cooldown the last observe left
		# must not refuse the next.
		_player.cooldowns.clear()
		_observe()
		var words := _readout.visible_words()
		assert_array(words).has_size(1)
		var text := WeaknessReadout.text_for(words[0]["word"])
		assert_object(digits.search(text)).override_failure_message(text).is_null()
		assert_str(text).not_contains(str(absf(figure)))
		assert_array(words[0].keys()).is_equal(["actor_id", "word", "at"])
		texts.append(text)

	assert_array(texts).contains_exactly(["weak to heat", "weak to heat", "weak to heat"])


func test_the_reveal_closes_with_the_observe_window() -> void:
	_build_scene({"heat": -0.5})
	_observe()
	var deadline := int(_enemy.observed_by[_player.actor_id])

	TestSupport.set_tick(_arena, deadline - 1)
	assert_array(_readout.visible_words()).has_size(1)

	TestSupport.set_tick(_arena, deadline)
	(
		assert_array(_readout.visible_words())
		. override_failure_message("the reveal is a window on the clock, not a permanent unlock")
		. is_empty()
	)


func test_an_unobserved_or_other_observers_body_shows_nothing() -> void:
	_build_scene({"heat": -0.5})
	(
		assert_array(_readout.visible_words())
		. override_failure_message("a body nobody observed reveals nothing")
		. is_empty()
	)

	var other := TestSupport.add_player_to_arena(self, _arena, "player:other")
	_enemy.mark_observed_by(other.actor_id, other.verb_controller.social_params.observed_by_ttl_ms)

	(
		assert_array(_readout.visible_words())
		. override_failure_message("another player's observe is not this player's reveal")
		. is_empty()
	)


func test_an_observed_body_with_no_weakness_reveals_nothing_extra() -> void:
	for resist: Dictionary in [{}, {"heat": 0.5}, {"heat": 0.0}, {"dark": -0.5}]:
		_build_scene(resist)

		_observe()

		(
			assert_array(_readout.visible_words())
			. override_failure_message("resist %s has no weakness to read" % [resist])
			. is_empty()
		)


## The reveal is a surface on top of observe, not a change to it: the Event and
## the attention line a weak body produces are the ones a body with no weakness
## produces. Two fresh identical scenes, so the only thing that differs is the
## table.
func test_observe_event_and_attention_line_are_unchanged_by_a_weakness() -> void:
	var weak := _observed_with_a_line({"heat": -0.5})
	var plain := _observed_with_a_line({})

	var weak_event: Dictionary = weak["event"]
	var plain_event: Dictionary = plain["event"]
	assert_array(weak_event.keys()).is_equal(plain_event.keys())
	assert_array(ContractLoader.validate("event", weak_event)).is_empty()
	assert_array(ContractLoader.validate("event", plain_event)).is_empty()
	# The id embeds the run epoch, which is per arena, so it is the one field two
	# scenes are allowed to differ on.
	weak_event.erase("id")
	plain_event.erase("id")
	assert_dict(weak_event).is_equal(plain_event)
	assert_array(weak["segments"]).is_not_empty()
	assert_array(weak["segments"]).is_equal(plain["segments"])


func test_the_word_is_the_largest_damage_multiplier_above_one() -> void:
	var table := {"heat": 0.25, "chill": -0.5, "shock": -0.25}
	var best := ""
	var best_multiplier := 1.0

	for type: String in ContractLoader.damage_types():
		var multiplier := Attack.from_shape("", 10.0, Attack.engine_type(type)).damage_multiplier(
			table
		)
		if multiplier > best_multiplier:
			best = type
			best_multiplier = multiplier

	assert_str(best).is_equal("chill")
	assert_str(Attack.weakness_of(table)).is_equal(best)


func test_a_weakness_in_a_disabled_type_is_never_revealed() -> void:
	assert_str(Attack.weakness_of({"dark": -1.0, "light": -1.0})).is_empty()
	assert_str(Attack.weakness_of({"dark": -1.0, "heat": -0.25})).is_equal("heat")


func test_most_weak_picks_the_largest_multiplier_and_ties_go_to_vocabulary_order() -> void:
	assert_str(Attack.weakness_of({"heat": -0.25, "shock": -0.75})).is_equal("shock")
	assert_str(Attack.weakness_of({"chill": -0.5, "shock": -0.5})).is_equal("chill")
	# Both clamp to -1.0, so they tie exactly as B4 would read them.
	assert_str(Attack.weakness_of({"heat": -3, "shock": -2})).is_equal("heat")


## A replicated dictionary can arrive in any key order, and the word must not
## depend on it.
func test_weakness_of_is_empty_for_an_empty_table_and_deterministic_over_insertion_order() -> void:
	assert_str(Attack.weakness_of({})).is_empty()
	var forward := {"heat": -0.5, "chill": -0.5}
	var backward := {"chill": -0.5, "heat": -0.5}

	assert_str(Attack.weakness_of(forward)).is_equal("heat")
	assert_str(Attack.weakness_of(backward)).is_equal("heat")


# --- The reaction a body leans to (RFC 0020 B4) ---------------------------------


func test_an_observed_body_shows_the_reaction_it_leans_to() -> void:
	_build_scene({}, "husk")
	assert_array(_readout.visible_leans()).is_empty()

	_observe()

	var leans := _readout.visible_leans()
	assert_array(leans).has_size(1)
	assert_str(leans[0]["actor_id"]).is_equal(_enemy.actor_id)
	assert_vector(leans[0]["at"]).is_equal(_enemy.global_position)
	assert_str(WeaknessReadout.lean_text_for(leans[0]["word"])).is_equal("leans to counter")
	assert_array(leans[0].keys()).is_equal(["actor_id", "word", "at"])
	assert_array(_readout.visible_words()).is_empty()


func test_another_players_observe_shows_no_lean() -> void:
	_build_scene({}, "husk")
	var other := TestSupport.add_player_to_arena(self, _arena, "player:other")
	_enemy.mark_observed_by(other.actor_id, other.verb_controller.social_params.observed_by_ttl_ms)
	assert_array(_readout.visible_leans()).is_empty()


## A miniboss has no row, so its three rates are equal and it leans nowhere.
func test_an_observed_body_with_equal_rates_shows_no_lean() -> void:
	_build_scene({}, "")
	_observe()
	assert_bool(_enemy.is_observed_by(_player.actor_id)).is_true()
	assert_array(_readout.visible_leans()).is_empty()


## A player and an NPC have no archetype to lean by.
func test_an_observed_player_or_npc_shows_no_lean() -> void:
	_build_scene({}, "husk")
	var ttl := _player.verb_controller.social_params.observed_by_ttl_ms
	var other := TestSupport.add_player_to_arena(self, _arena, "player:other")
	var npc: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(_arena, "npc:near", Vector2(0.0, -80.0))
	)
	for body: Actor in [other, npc]:
		body.mark_observed_by(_player.actor_id, ttl)
		assert_bool(body.is_observed_by(_player.actor_id)).is_true()
		assert_array(WeaknessReadout.lines_over(body)).is_empty()
	assert_array(_readout.visible_leans()).is_empty()


## A soothed body can still react, so what it leans to is still worth reading (R2).
func test_a_soothed_body_still_shows_its_lean() -> void:
	_build_scene({}, "husk")
	_enemy.disposition = 0.0
	assert_str(_enemy.disposition_kind()).is_not_equal(Actor.DISPOSITION_HOSTILE)

	_observe()

	var leans := _readout.visible_leans()
	assert_array(leans).has_size(1)
	assert_str(WeaknessReadout.lean_text_for(leans[0]["word"])).is_equal("leans to counter")


func test_the_lean_closes_with_the_observe_window() -> void:
	_build_scene({}, "husk")
	_observe()
	var deadline := int(_enemy.observed_by[_player.actor_id])

	TestSupport.set_tick(_arena, deadline - 1)
	assert_array(_readout.visible_leans()).has_size(1)
	TestSupport.set_tick(_arena, deadline)
	assert_array(_readout.visible_leans()).is_empty()


func test_the_lean_text_contains_no_digit() -> void:
	var digits := RegEx.create_from_string("[0-9%]")
	for reaction: String in Clash.REACTIONS:
		var text := WeaknessReadout.lean_text_for(reaction)
		assert_str(text).is_equal("leans to %s" % reaction)
		assert_object(digits.search(text)).override_failure_message(text).is_null()


## Both phrases at once: the weakness keeps its place and the lean stacks above it.
func test_a_body_with_a_weakness_and_a_lean_shows_both() -> void:
	_build_scene({"heat": -0.5}, "husk")
	_observe()

	var words := _readout.visible_words()
	assert_array(words).has_size(1)
	assert_str(words[0]["word"]).is_equal("heat")
	assert_array(words[0].keys()).is_equal(["actor_id", "word", "at"])
	assert_array(_readout.visible_leans()).has_size(1)
	assert_array(WeaknessReadout.lines_over(_enemy)).is_equal(["weak to heat", "leans to counter"])

	_enemy.resist = {}
	assert_array(WeaknessReadout.lines_over(_enemy)).is_equal(["leans to counter"])
	_enemy.resist = {"heat": -0.5}
	_enemy.archetype = ""
	assert_array(WeaknessReadout.lines_over(_enemy)).is_equal(["weak to heat"])


# --- What a body's points bought (RFC 0021 B4) ----------------------------------


func test_an_observed_body_names_each_spend_in_order_with_repeats() -> void:
	_build_scene({})
	_enemy.rank = "unique"
	_enemy.spends = ["speed", "speed", "big_blow"]
	assert_array(_readout.visible_spends()).is_empty()

	_observe()

	var spends := _readout.visible_spends()
	assert_array(spends).has_size(1)
	assert_str(spends[0]["actor_id"]).is_equal(_enemy.actor_id)
	assert_str(spends[0]["word"]).is_equal("fast, fast, crushing")
	assert_vector(spends[0]["at"]).is_equal(_enemy.global_position)
	assert_array(spends[0].keys()).is_equal(["actor_id", "word", "at"])


func test_each_spend_has_its_own_word() -> void:
	_build_scene({})
	var words := {"might": "strong", "speed": "fast", "guard": "tough", "big_blow": "crushing"}
	for spend: String in ContractFloorChecks.SPENDS:
		_enemy.spends = [spend]
		assert_array(WeaknessReadout.lines_over(_enemy)).is_equal([words[spend]])


## No lean and no weakness: the spends stand alone.
func test_spends_show_with_no_lean_and_no_weakness() -> void:
	_build_scene({}, "")
	_enemy.spends = ["might"]
	_observe()
	assert_array(_readout.visible_words()).is_empty()
	assert_array(_readout.visible_leans()).is_empty()
	assert_array(_readout.visible_spends()).has_size(1)
	assert_array(WeaknessReadout.lines_over(_enemy)).is_equal(["strong"])


func test_a_body_with_no_spends_shows_no_spend_line() -> void:
	_build_scene({"heat": -0.5}, "husk")
	_enemy.rank = "grunt"
	_observe()
	assert_bool(_enemy.is_observed_by(_player.actor_id)).is_true()
	assert_array(_readout.visible_spends()).is_empty()
	assert_array(WeaknessReadout.lines_over(_enemy)).is_equal(["weak to heat", "leans to counter"])


func test_the_spends_stack_above_the_weakness_and_the_lean() -> void:
	_build_scene({"heat": -0.5}, "husk")
	_enemy.spends = ["guard", "might"]
	assert_array(WeaknessReadout.lines_over(_enemy)).is_equal(
		["weak to heat", "leans to counter", "tough, strong"]
	)


func test_another_players_observe_shows_no_spends() -> void:
	_build_scene({})
	_enemy.spends = ["might"]
	var other := TestSupport.add_player_to_arena(self, _arena, "player:other")
	_enemy.mark_observed_by(other.actor_id, other.verb_controller.social_params.observed_by_ttl_ms)
	assert_array(_readout.visible_spends()).is_empty()


func test_the_spends_close_with_the_observe_window() -> void:
	_build_scene({})
	_enemy.spends = ["might"]
	_observe()
	var deadline := int(_enemy.observed_by[_player.actor_id])

	TestSupport.set_tick(_arena, deadline - 1)
	assert_array(_readout.visible_spends()).has_size(1)
	TestSupport.set_tick(_arena, deadline)
	assert_array(_readout.visible_spends()).is_empty()


func test_the_spend_line_contains_no_digit_and_no_rate() -> void:
	_build_scene({})
	_enemy.rank = "unique"
	_enemy.spends.assign(ContractFloorChecks.SPENDS)
	var digits := RegEx.create_from_string("[0-9%]")
	for text: String in WeaknessReadout.lines_over(_enemy):
		assert_object(digits.search(text)).override_failure_message(text).is_null()


## With a spend line the whole stack starts above the bars; without one it stands where it
## always has.
func test_the_stack_clears_the_bars_only_when_there_are_spends() -> void:
	_build_scene({"heat": -0.5}, "husk")
	var plain := _enemy.half_extent() + WeaknessReadout.MARGIN_PX
	assert_float(WeaknessReadout.first_line_lift(_enemy)).is_equal(plain)

	_enemy.spends = ["might"]
	var top := 0.0
	for bar: String in ["BodyBar", "HpBar", "WillBar", "ManaBar", "TelegraphBar"]:
		top = minf(top, (_enemy.get_node(bar) as Control).position.y)
	assert_float(top).is_less(0.0)
	# The lift is a baseline, so the letters' descent has to clear the bars too.
	var descent := ThemeDB.fallback_font.get_descent(WeaknessReadout.FONT_SIZE)
	assert_float(WeaknessReadout.first_line_lift(_enemy) - descent).is_greater(-top)


## Where the lines are drawn: the first at the body's lift, each later one above the last,
## and every one centred on the body.
func test_the_lines_are_placed_upward_from_the_bodys_lift() -> void:
	_build_scene({"heat": -0.5}, "husk")
	for spends: Array in [[], ["might"]]:
		_enemy.spends.assign(spends)
		var placed := WeaknessReadout.placed_lines_over(_enemy)
		var texts: Array = placed.map(func(line: Dictionary) -> String: return line["text"])
		assert_array(texts).is_equal(WeaknessReadout.lines_over(_enemy))

		var above := _enemy.global_position.y - WeaknessReadout.first_line_lift(_enemy)
		assert_float(placed[0]["at"].y).is_equal_approx(above, 0.01)
		for line: Dictionary in placed:
			var size := ThemeDB.fallback_font.get_string_size(
				line["text"], HORIZONTAL_ALIGNMENT_LEFT, -1.0, WeaknessReadout.FONT_SIZE
			)
			assert_float(line["at"].y).is_equal_approx(above, 0.01)
			assert_float(line["at"].x + size.x * 0.5).is_equal_approx(
				_enemy.global_position.x, 0.01
			)
			above -= size.y


## A local scene with the one hostile in reach. The readout is the one
## `PlayerLocalSurfaces` attaches to the offline authoritative body, so building
## the scene also exercises the attachment.
func _build_scene(resist: Dictionary, archetype := "") -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = TestSupport.add_player_to_arena(self, _arena, "player:reader")
	_player.global_position = Vector2.ZERO
	_enemy = auto_free(TestSupport.add_enemy_to_arena(_arena, HUSK_ID, ENEMY_AT))
	_enemy.resist = resist
	_enemy.archetype = archetype
	_readout = _player.get_node_or_null(WeaknessReadout.NODE_NAME)
	(
		assert_object(_readout)
		. override_failure_message("the local body carries no readout")
		. is_not_null()
	)


## The real verb, so the window and the Event are the ones observe produces.
func _observe() -> Dictionary:
	var event := _player.verb_controller.resolve("observe", {"target": _enemy})
	assert_str(event["outcome"]).is_equal("success")
	return event


## A fresh scene with the enemy attending to the player, observed once through
## the verb, and what that left behind. The scene is freed afterwards so the next
## one starts from the same arena state.
func _observed_with_a_line(resist: Dictionary) -> Dictionary:
	EventSink.clear()
	_build_scene(resist)
	_enemy.attention_id = _player.actor_id
	var event := _observe()
	var line: AttentionLine = _player.get_node_or_null("AttentionLine")
	var segments := line.visible_segments()
	_arena.free()
	return {"event": event, "segments": segments}
