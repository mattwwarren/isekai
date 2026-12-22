extends GdUnitTestSuite

# RFC 0018 H2 (#1085): the authority side of the status strip. `StatusFeed`
# builds the owner-only view (streak, turns taken, open chains, running regens),
# sanitises what a client receives, and never broadcasts (D-AUTH). The two living
# forms that last across turns get an entry; aura and convert do not (operator
# resolution R1/R2). The send path needs a peer and is pinned over the real ENet
# loopback in `test_networking_status_feed.gd`. No test hits a model (D-LLM).

const FEED_PATH := "res://actors/status_feed.gd"
const COMPONENT_PATH := "res://actors/verb_momentum_component.gd"
const PLAYER_SCENE := "res://scenes/player_actor.tscn"
const ENEMY_SCENE := "res://scenes/enemy_square.tscn"
const CHAIN_SKILL := "skill:chain"
const VIEW_KEYS := ["streak_verb", "streak", "turns_taken", "chains", "regens", "openings"]

var _arena: Arena
var _player: PlayerActor
var _clock: TimelineClock


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena._floor_loaded = true
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_clock = TimelineClock.new()


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## A player outside any arena: no clock advances it but the one a case holds.
func _bare_body() -> PlayerActor:
	var body: PlayerActor = auto_free(TestSupport.make_player("player:bare"))
	add_child(body)
	body.global_position = Vector2.ZERO
	return body


func _keys_of(actor: Actor, view: Dictionary) -> Array:
	var keys: Array = []
	for entry: Dictionary in StatusReadout.entries(actor, view):
		keys.append(entry["key"])
	return keys


# --- The view -----------------------------------------------------------------


func test_the_view_tracks_the_streak_and_its_reset() -> void:
	var enemy := MomentumSupport.opponent_beside(self, _arena, _player)
	assert_dict(StatusFeed.view_of(_player)).contains_key_value("streak", 0)
	MomentumSupport.press(_player, VerbParams.STRIKE, {"target": enemy})
	MomentumSupport.press(_player, VerbParams.STRIKE, {"target": enemy})
	var view := StatusFeed.view_of(_player)
	assert_array(view.keys()).is_equal(VIEW_KEYS)
	assert_str(view["streak_verb"]).is_equal("strike")
	assert_int(view["streak"]).is_equal(2)
	assert_int(view["turns_taken"]).is_equal(_player.turns_taken)
	MomentumSupport.press(_player, VerbParams.DODGE, {})
	view = StatusFeed.view_of(_player)
	assert_str(view["streak_verb"]).is_equal("dodge")
	assert_int(view["streak"]).is_equal(1)
	_player.take_damage(5.0, "enemy:test")
	view = StatusFeed.view_of(_player)
	assert_str(view["streak_verb"]).is_equal("")
	assert_int(view["streak"]).is_equal(0)


# --- Open chain (R2) ----------------------------------------------------------


func test_an_open_chain_shows_turns_left_and_drops_when_the_window_closes() -> void:
	var body := _bare_body()
	(
		assert_bool(
			EffectSupport.prime_and_grant(
				body, [EffectSupport.chain("dodge", "strike", 2)], {"id": CHAIN_SKILL}
			)
		)
		. is_true()
	)
	var expected := [3, 2, 1]
	for turns_left: int in expected:
		var view := StatusFeed.view_of(body)
		assert_array(view["chains"]).is_equal(
			[{"from": "dodge", "to": "strike", "turns_left": turns_left}]
		)
		assert_array(_keys_of(body, view)).contains(["chain"])
		_clock.advance(body)
	var closed := StatusFeed.view_of(body)
	assert_array(closed["chains"]).is_empty()
	assert_array(_keys_of(body, closed)).not_contains(["chain"])


# --- Running regen (R2) -------------------------------------------------------


func test_a_running_regen_shows_turns_left_and_pool_and_drops_at_expiry() -> void:
	var body := _bare_body()
	EffectSupport.apply_effects(body, "regen_skill", [EffectSupport.regen("hp", 5.0, 3)])
	assert_array(StatusFeed.view_of(body)["regens"]).is_equal([{"pool": "hp", "turns_left": 3}])
	var entry: Dictionary = StatusReadout.entries(body, StatusFeed.view_of(body))[0]
	assert_str(entry["tail"]).is_equal("3 turns left")
	TestSupport.assert_color(self, entry["hue"], UITokens.POOL_HP, "regen row hue")
	_clock.advance(body)
	assert_array(StatusFeed.view_of(body)["regens"]).is_equal([{"pool": "hp", "turns_left": 2}])
	_clock.advance(body)
	_clock.advance(body)
	var gone := StatusFeed.view_of(body)
	assert_array(gone["regens"]).is_empty()
	assert_array(_keys_of(body, gone)).is_empty()


func test_a_will_regen_names_will_and_two_regens_on_one_pool_give_one_row() -> void:
	var body := _bare_body()
	EffectSupport.apply_effects(body, "regen_a", [EffectSupport.regen("will", 5.0, 2)])
	EffectSupport.apply_effects(body, "regen_b", [EffectSupport.regen("will", 5.0, 4)])
	assert_array(StatusFeed.view_of(body)["regens"]).is_equal([{"pool": "will", "turns_left": 4}])


# --- Opening (RFC 0020 B3) ----------------------------------------------------


func test_the_view_carries_an_open_opening_and_drops_it() -> void:
	var enemy := MomentumSupport.opponent_beside(self, _arena, _player)
	assert_array(StatusFeed.view_of(_player)["openings"]).is_empty()
	_player.opening_component.record(enemy)
	var view := StatusFeed.view_of(_player)
	assert_array(view["openings"]).is_equal([{"actor_id": enemy.actor_id, "turns_left": 2}])
	assert_dict(StatusFeed.sanitise(view)).is_equal(view)
	_clock.advance(_player)
	var later := StatusFeed.view_of(_player)
	assert_array(later["openings"]).is_equal([{"actor_id": enemy.actor_id, "turns_left": 1}])
	assert_int(later.hash()).is_not_equal(view.hash())
	assert_bool(_player.opening_component.spend(enemy)).is_true()
	assert_array(StatusFeed.view_of(_player)["openings"]).is_empty()


## A body whose components are not there yet reads as holding no opening.
func test_a_body_with_no_opening_component_reads_empty() -> void:
	var body := _bare_body()
	body.opening_component = null
	assert_dict(StatusFeed.view_of(body)).is_equal(StatusFeed.empty_view())


# --- Aura and convert make no entry (R2) --------------------------------------


func test_aura_and_convert_skills_fire_and_make_no_entry() -> void:
	var enemy := MomentumSupport.opponent_beside(self, _arena, _player)
	(
		assert_bool(
			EffectSupport.prime_and_grant(
				_player, [EffectSupport.aura(120.0, 0.1)], {"id": "skill:aura"}
			)
		)
		. is_true()
	)
	(
		assert_bool(
			SkillLedger.apply_grant(
				_player.actor_id,
				TestSupport.make_effect_skill(
					[EffectSupport.convert("hp", "will", 0.5)], {"id": "skill:convert"}
				)
			)
		)
		. is_true()
	)
	var fired: Array = EffectSupport.read_effective(_player, VerbParams.STRIKE)["fired_skill_ids"]
	assert_array(fired).contains(["skill:aura", "skill:convert"])
	MomentumSupport.press(_player, VerbParams.STRIKE, {"target": enemy})
	var view := StatusFeed.view_of(_player)
	assert_array(view["chains"]).is_empty()
	assert_array(view["regens"]).is_empty()
	for key: String in _keys_of(_player, view):
		assert_bool(key.begins_with("chain") or key.begins_with("regen")).is_false()


# --- Source constraints -------------------------------------------------------


func test_the_feed_declares_one_owner_only_rpc_and_never_broadcasts() -> void:
	var text := FileAccess.get_file_as_string(FEED_PATH)
	assert_str(text).is_not_empty()
	assert_int(text.count("@rpc")).is_equal(1)
	assert_str(text).contains('@rpc("authority", "call_remote", "reliable")')
	assert_str(text).contains(".rpc_id(")
	assert_bool(text.contains(".rpc(")).override_failure_message("broadcast rpc").is_false()


func test_the_receiver_guards_arena_and_target_before_any_store() -> void:
	var text := FileAccess.get_file_as_string(FEED_PATH)
	var start := text.find("func _receive_status")
	assert_int(start).is_greater_equal(0)
	var guard_at := text.find("\tif ", start)
	var guard_end := text.find(":\n", guard_at)
	var guard := text.substr(guard_at, guard_end - guard_at)
	assert_str(guard).contains("arena == null")
	assert_str(guard).contains("target_peer_id != multiplayer.get_unique_id()")
	var store_at := text.find("_received =", start)
	assert_int(store_at).is_greater(guard_end)


func test_the_feed_emits_nothing() -> void:
	var text := FileAccess.get_file_as_string(FEED_PATH)
	for banned: String in ["EventSink", "log_event", "push_warning", "print("]:
		assert_bool(text.contains(banned)).override_failure_message(banned).is_false()


func test_the_component_still_declares_no_rpc() -> void:
	assert_bool(FileAccess.get_file_as_string(COMPONENT_PATH).contains("@rpc")).is_false()


func test_no_synchronizer_replicates_any_status_state() -> void:
	var banned := [
		"VerbMomentumComponent",
		"StatusFeed",
		"turns_taken",
		"streak",
		"chains",
		"regens",
		"OpeningComponent",
		"openings",
	]
	var fight := TestSupport.make_combat_arena(_arena, _player)
	var enemy: EnemySquare = auto_free(fight["enemy"])
	MomentumSupport.assert_not_replicated(
		self, _player, "ServerStateSynchronizer", PLAYER_SCENE, banned
	)
	MomentumSupport.assert_not_replicated(
		self, _player, "PredictedStateSynchronizer", PLAYER_SCENE, banned
	)
	MomentumSupport.assert_not_replicated(
		self, enemy, "MultiplayerSynchronizer", ENEMY_SCENE, banned
	)


# --- Receiver and view_for without a peer -------------------------------------


func test_a_feed_outside_an_arena_ignores_a_direct_receive() -> void:
	var feed: StatusFeed = auto_free(StatusFeed.new())
	add_child(feed)
	feed._receive_status(1, {"streak_verb": "strike", "streak": 3})
	assert_dict(feed.received_view()).is_equal(StatusFeed.empty_view())


func test_view_for_a_non_replica_is_the_live_view() -> void:
	var enemy := MomentumSupport.opponent_beside(self, _arena, _player)
	MomentumSupport.press(_player, VerbParams.STRIKE, {"target": enemy})
	assert_dict(StatusFeed.view_for(_player)).is_equal(StatusFeed.view_of(_player))
	assert_int(StatusFeed.view_for(_player)["streak"]).is_equal(1)


# --- Sanitising ---------------------------------------------------------------


func test_sanitise_clamps_negative_counts() -> void:
	var out := StatusFeed.sanitise({"streak_verb": "strike", "streak": -4, "turns_taken": -2})
	assert_str(out["streak_verb"]).is_equal("")
	assert_int(out["streak"]).is_equal(0)
	assert_int(out["turns_taken"]).is_equal(0)
	var big := StatusFeed.sanitise({"streak_verb": "strike", "streak": 5000})
	assert_int(big["streak"]).is_equal(5000)


func test_the_raw_streak_count_changes_the_view_hash_past_display_width() -> void:
	var body := _bare_body()
	body.verb_momentum_component._last_verb = "strike"
	body.verb_momentum_component._run = 999
	var at_limit := StatusFeed.view_of(body)
	body.verb_momentum_component._run = 1000
	var past_limit := StatusFeed.view_of(body)
	assert_int(at_limit["streak"]).is_equal(999)
	assert_int(past_limit["streak"]).is_equal(1000)
	assert_int(past_limit.hash()).is_not_equal(at_limit.hash())
	var entry: Dictionary = StatusReadout.entries(body, past_limit)[0]
	assert_str(entry["tail"]).is_equal("strike ×999")


func test_sanitise_keeps_long_chains_and_clamps_long_regens() -> void:
	var out := (
		StatusFeed
		. sanitise(
			{
				"chains":
				[
					{"from": "dodge", "to": "strike", "turns_left": 250},
					{"from": "dodge", "to": "block", "turns_left": 0},
					{"from": "dodge", "to": "jump", "turns_left": 2.5},
				],
				"regens":
				[
					{"pool": "hp", "turns_left": 250},
					{"pool": "will", "turns_left": 0},
				],
			}
		)
	)
	assert_array(out["chains"]).is_equal([{"from": "dodge", "to": "strike", "turns_left": 250}])
	assert_array(out["regens"]).is_equal(
		[{"pool": "hp", "turns_left": ContractLoader.DURATION_TURNS_MAX}]
	)


func test_sanitise_drops_unknown_verbs_and_pools() -> void:
	var out := (
		StatusFeed
		. sanitise(
			{
				"streak_verb": "fireball",
				"streak": 3,
				"chains":
				[
					{"from": "parry", "to": "strike", "turns_left": 3},
					{"from": "fireball", "to": "strike", "turns_left": 3},
					{"from": "dodge", "to": "parry", "turns_left": 3},
					"not a row",
				],
				"regens": [{"pool": "mana", "turns_left": 2}, {"pool": "hp", "turns_left": 2}],
			}
		)
	)
	assert_str(out["streak_verb"]).is_equal("")
	assert_int(out["streak"]).is_equal(0)
	assert_array(out["chains"]).is_equal([{"from": "parry", "to": "strike", "turns_left": 3}])
	assert_array(out["regens"]).is_equal([{"pool": "hp", "turns_left": 2}])


func test_sanitise_truncates_lists_to_their_closed_sets() -> void:
	var chains: Array = []
	for index: int in TurnBasedCombat.TURN_ACTIONS.size() + 3:
		chains.append({"from": "dodge", "to": "strike", "turns_left": 1 + index})
	var regens: Array = []
	for index: int in 5:
		regens.append({"pool": "hp", "turns_left": 1 + index})
	var out := StatusFeed.sanitise({"chains": chains, "regens": regens})
	assert_int((out["chains"] as Array).size()).is_equal(TurnBasedCombat.TURN_ACTIONS.size())
	assert_int((out["regens"] as Array).size()).is_equal(StatModifiers.REGEN_TARGETS.size())


func test_sanitise_bounds_opening_rows() -> void:
	var longest := "e".repeat(StatusFeed.MAX_ACTOR_ID_LENGTH)
	var rows: Array = [
		"not a row",
		{"actor_id": "", "turns_left": 1},
		{"actor_id": 7, "turns_left": 1},
		{"actor_id": longest + "e", "turns_left": 1},
		{"actor_id": "enemy:lapsed", "turns_left": 0},
		{"actor_id": "enemy:float", "turns_left": 1.5},
		{"turns_left": 1},
		{"actor_id": longest, "turns_left": 1, "extra": true},
		{"actor_id": "enemy:near", "turns_left": 250},
	]
	(
		assert_array(StatusFeed.sanitise({"openings": rows})["openings"])
		. is_equal(
			[
				{"actor_id": longest, "turns_left": 1},
				{"actor_id": "enemy:near", "turns_left": OpeningComponent.OPENING_TURNS},
			]
		)
	)
	var many: Array = []
	for index: int in StatusFeed.MAX_OPENINGS + 3:
		many.append({"actor_id": "enemy:%d" % index, "turns_left": 1})
	assert_array(StatusFeed.sanitise({"openings": many})["openings"]).is_equal(
		many.slice(0, StatusFeed.MAX_OPENINGS)
	)


func test_sanitise_ignores_a_non_dictionary_and_always_returns_six_typed_keys() -> void:
	for bad: Variant in [null, [], "view", 3]:
		assert_dict(StatusFeed.sanitise(bad)).is_empty()
	var cases: Array = [
		{},
		{"streak_verb": 4, "streak": "x", "turns_taken": 1.5, "chains": "no", "regens": {}},
		{"openings": null},
		{"streak_verb": "strike", "streak": 2, "turns_taken": 7},
	]
	for view: Dictionary in cases:
		var out := StatusFeed.sanitise(view)
		assert_array(out.keys()).is_equal(VIEW_KEYS)
		assert_int(typeof(out["streak_verb"])).is_equal(TYPE_STRING)
		assert_int(typeof(out["streak"])).is_equal(TYPE_INT)
		assert_int(typeof(out["turns_taken"])).is_equal(TYPE_INT)
		assert_int(typeof(out["chains"])).is_equal(TYPE_ARRAY)
		assert_int(typeof(out["regens"])).is_equal(TYPE_ARRAY)
		assert_int(typeof(out["openings"])).is_equal(TYPE_ARRAY)
		assert_array(out["openings"]).is_empty()
		assert_dict(StatusFeed.sanitise(out)).is_equal(out)


# --- Change detection ---------------------------------------------------------


func test_the_view_hash_is_stable_and_moves_with_chains_and_regens() -> void:
	var body := _bare_body()
	assert_int(StatusFeed.view_of(body).hash()).is_equal(StatusFeed.view_of(body).hash())
	var before := StatusFeed.view_of(body).hash()
	EffectSupport.apply_effects(body, "regen_skill", [EffectSupport.regen("hp", 5.0, 3)])
	var with_regen := StatusFeed.view_of(body).hash()
	assert_int(with_regen).is_not_equal(before)
	(
		assert_bool(
			EffectSupport.prime_and_grant(
				body, [EffectSupport.chain("dodge", "strike", 2)], {"id": CHAIN_SKILL}
			)
		)
		. is_true()
	)
	var view := StatusFeed.view_of(body)
	assert_array(view["chains"]).is_not_empty()
	assert_int(view.hash()).is_not_equal(with_regen)
	_clock.advance(body)
	assert_int(StatusFeed.view_of(body).hash()).is_not_equal(view.hash())
