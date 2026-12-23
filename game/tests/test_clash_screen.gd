extends GdUnitTestSuite

## The clash on screen (RFC 0020 B4): a drawn reaction floats its word over the body
## that drew it, and a rung floats its word over the striker, on every peer. The
## authority stamps `Actor.clash_mark` and `HitFeedbackComponent` diffs it, so these
## cases move the mark and read the word back; what stamps it is pinned by
## `test_clash_reactions.gd` and `test_clash_ladder.gd`.

const ClashWords = preload("res://ui/clash_words.gd")
const FIXTURE_FORMAT := "%s/fixtures/floor/valid/01_basic.json"
const HOSTILE_ID := TestSupport.ROOM_ONE_HOSTILE_ID
const GAP_PX := 20.0
const SEED_LIMIT := 5000
const ROOMY_HP := 1.0e6
## mark -> its word, spelled out: a reworded screen edits this on purpose.
const SAID := {
	Clash.DODGE: "Dodged",
	Clash.BLOCK: "Blocked",
	Clash.COUNTER: "Countered",
	Clash.TURNED: "Turned",
	Clash.STUMBLE: "Stumbled",
	Clash.CHIP: "Hurt",
	Clash.BACKLASH: "Backlash",
}

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare
var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	HitStop.reset()
	DamageNumbers.clear()
	_net = null
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var bodies := TestSupport.make_combat_arena(_arena)
	_player = bodies["player"]
	_enemy = bodies["enemy"]


func after_test() -> void:
	if _net != null:
		_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	HitStop.reset()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_each_mark_floats_its_own_word_once() -> void:
	assert_array(SAID.keys()).is_equal(Clash.MARKS)
	for mark: String in Clash.MARKS:
		DamageNumbers.clear()
		_mark(_enemy, mark)
		await _settle()
		assert_str(_said(_enemy)).is_equal(SAID[mark])
		assert_array(LedgerSupport.floating_texts()).is_equal([SAID[mark]])
		assert_str(_said(_player)).is_empty()


func test_the_word_is_drawn_in_its_own_colour_for_its_own_span() -> void:
	var params := _enemy.feedback_params
	_mark(_enemy, Clash.DODGE)
	await _settle()
	var label: Label = DamageNumbers.live_labels()[0]
	TestSupport.assert_color(
		self, label.get_theme_color("font_color"), params.clash_word_color, "the clash word"
	)
	for pool: StringName in [&"hp", &"will", &"mana", &"body"]:
		assert_bool(params.clash_word_color == PoolReadout.hue(pool)).is_false()
	assert_int(params.clash_word_fade_ms).is_greater(params.number_fade_ms)


## The sequence is what a peer diffs, so a repeat is said again.
func test_the_same_mark_twice_is_said_twice() -> void:
	for _time: int in 2:
		_mark(_enemy, Clash.BLOCK)
		await _settle()
	assert_array(LedgerSupport.floating_texts()).is_equal(["Blocked", "Blocked"])


## A late joiner is handed a body that was already marked.
func test_a_body_that_arrives_marked_replays_nothing() -> void:
	var late := TestSupport.make_enemy("enemy:late")
	late.clash_mark = Vector2i(3, Clash.MARKS.find(Clash.COUNTER))
	_arena.actors.add_child(late, true)
	late.set_physics_process(false)
	await _settle()
	assert_str(_said(late)).is_empty()
	assert_array(LedgerSupport.floating_texts()).is_empty()


func test_a_chip_shows_its_number_and_its_word_on_different_rows() -> void:
	Clash.land_rung(_player, _enemy, Clash.CHIP_PRESSURE)
	await _settle()
	assert_array(LedgerSupport.floating_texts()).contains_exactly_in_any_order(["4", "Hurt"])
	_assert_rows_above("4", "Hurt", 2)


func test_a_block_shows_the_softened_number_under_its_word() -> void:
	_enemy.hp -= 6.0
	_mark(_enemy, Clash.BLOCK)
	await _settle()
	_assert_rows_above("6", "Blocked", 1)


## Side by side the two bodies are closer than the words are wide, so on one row
## they would print over each other.
func test_a_counters_two_words_take_different_rows() -> void:
	assert_float(_player.global_position.y).is_equal(_enemy.global_position.y)
	_mark(_enemy, Clash.COUNTER)
	_mark(_player, Clash.TURNED)
	await _settle()
	_assert_rows_above("Countered", "Turned", 1)


## Two skills fired on the beat that drew the reaction hold the first two rows.
func test_the_word_sits_above_the_skill_lines_of_its_frame() -> void:
	var granted := LedgerSupport.grant_many(self, _player.actor_id, 2)
	var ids := PackedStringArray([granted[0]["id"], granted[1]["id"]])
	_player.recent_skill_fires = ids
	_player.skill_fire_seq += 2
	_mark(_player, Clash.BLOCK)
	await _settle()
	assert_array(LedgerSupport.floating_texts()).has_size(3)
	_assert_rows_above(SkillReadout.fire_line(granted[0]), "Blocked", 2)


func test_a_headless_server_draws_no_word() -> void:
	HitStop.headless_override = HitStop.HeadlessOverride.FORCE_SERVER
	_mark(_enemy, Clash.DODGE)
	await _settle()
	assert_str(_said(_enemy)).is_equal("Dodged")
	assert_array(LedgerSupport.floating_texts()).is_empty()


## D-ODDS: no odds, rate or pressure reaches the screen.
func test_no_word_carries_a_number() -> void:
	var digits := RegEx.create_from_string("[0-9%]")
	assert_array(ClashWords.WORDS.keys()).is_equal(Clash.MARKS)
	for word: String in ClashWords.WORDS.values():
		assert_str(word).is_not_empty()
		assert_object(digits.search(word)).override_failure_message(word).is_null()


func test_an_index_outside_the_marks_has_no_word() -> void:
	for index: int in [-1, Clash.MARKS.size()]:
		assert_str(ClashWords.word_for(index)).is_empty()


## Any of the three bodies can strike or react, so each carries the mark: on change,
## and with the spawn, so a joiner seeds from it.
func test_every_body_scene_replicates_the_mark_on_change() -> void:
	var path := NodePath(".:clash_mark")
	var bodies := {
		"ServerStateSynchronizer": [_player],
		"MultiplayerSynchronizer":
		[_enemy, TestSupport.add_npc_to_arena(_arena, "npc:near", Vector2(0.0, -80.0))],
	}
	for synchronizer: String in bodies:
		for body: Actor in bodies[synchronizer]:
			var sync := body.get_node(synchronizer) as MultiplayerSynchronizer
			var config := sync.replication_config
			var label := body.actor_id
			assert_bool(config.has_property(path)).override_failure_message(label).is_true()
			if not config.has_property(path):
				continue
			assert_bool(config.property_get_spawn(path)).override_failure_message(label).is_true()
			(
				assert_int(config.property_get_replication_mode(path))
				. override_failure_message(label)
				. is_equal(SceneReplicationConfig.REPLICATION_MODE_ON_CHANGE)
			)


## The authority draws and lands; the guest's mirror of each body says it (D-AUTH).
func test_a_guest_sees_a_reaction_on_a_hostile_and_a_rung_on_itself() -> void:
	_net = NetLoopback.new(get_tree())
	var doc := TestSupport.make_floor_doc(FIXTURE_FORMAT % ContractLoader.contract_dir())
	assert_bool(await _net.build_after_connect(doc)).is_true()
	var client_hostile := await _net.client_actor_when(
		HOSTILE_ID, func(_actor: Actor) -> bool: return true
	)
	assert_object(client_hostile).override_failure_message("the hostile never came").is_not_null()
	if client_hostile == null:
		return
	var peer_id := _net.client_api.get_unique_id()
	var client_player := _net.client_arena.actor_for_peer(peer_id)
	var server_player := _net.server_arena.actor_for_peer(peer_id)
	var server_hostile := _net.server_arena.actor_for_id(HOSTILE_ID) as EnemySquare
	server_player.hp_max = ROOMY_HP
	server_player.hp = ROOMY_HP
	TestSupport.place_at_edge_gap(server_hostile, server_player, GAP_PX)

	_net.server_arena.clash_enabled = true
	assert_bool(_seed_a_dodge(server_player, server_hostile)).is_true()
	assert_str(Clash.react(server_player, server_hostile)).is_equal(Clash.DODGE)
	await _net.pump_until(func() -> bool: return not _said(client_hostile).is_empty())
	assert_str(_said(client_hostile)).is_equal("Dodged")
	assert_str(_said(client_player)).is_empty()

	Clash.land_rung(server_player, server_hostile, Clash.STUMBLE_PRESSURE)
	await _net.pump_until(func() -> bool: return not _said(client_player).is_empty())
	assert_str(_said(client_player)).is_equal("Stumbled")
	assert_str(_said(client_hostile)).is_equal("Dodged")


## The stamp `Clash` leaves, without the draw that leads to it.
func _mark(body: Actor, mark: String) -> void:
	body.clash_mark = Vector2i(body.clash_mark.x + 1, Clash.MARKS.find(mark))


func _said(body: Actor) -> String:
	return body.hit_feedback_component.last_clash_word


func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame


## `upper` floats `rows` text rows above `lower`. The labels drift at their own
## speeds, so this allows under half a row.
func _assert_rows_above(lower: String, upper: String, rows: int) -> void:
	var at := {}
	for label: Label in DamageNumbers.live_labels():
		at[label.text] = label.position.y
	assert_array(at.keys()).contains([lower, upper])
	var step := DamageNumbers.feedback_params.text_row_step_px
	assert_float(float(at[lower]) - float(at[upper])).is_equal_approx(rows * step, step * 0.45)


## Sets the first run seed whose next draw for `hostile` is a dodge.
func _seed_a_dodge(striker: Actor, hostile: EnemySquare) -> bool:
	var odds := Clash.chances(hostile.archetype, hostile, striker)
	for candidate: int in range(1, SEED_LIMIT):
		_net.server_arena.run_state.run_seed = candidate
		var rng := striker.verb_controller.resolution_rng("clash", hostile.actor_id)
		if Clash.draw(odds, rng) == Clash.DODGE:
			return true
	return false
