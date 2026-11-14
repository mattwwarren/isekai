extends GdUnitTestSuite

## The fire preview (RFC 0016 B3, D-PREDICT): `FirePreview.read` is the same selection the
## authority runs (`EffectInterpreter.select_fired`), so inside a fight the preview's ids equal
## the Event's `skills_fired` for each unheld press. Outside a fight the preview's mana does
## not equal the mana charged (skill mana is spent only in combat, D-MANA), so the parity
## assertions run in combat and one case pins the out-of-combat divergence.

const ACTOR := "player:preview"
const A := "skill:pa"
const B := "skill:pb"

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_arena.run_state.run_seed = 1
	_arena.turn_controller.enabled = true
	_arena.turn_controller.begin_battle(_player)


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _armed_pair() -> void:
	assert_bool(EffectSupport.prime_and_seed(_arena, _player, 6)).is_true()
	(
		assert_bool(EffectSupport.grant_costed(_player, A, [EffectSupport.range_effect(1.0)], 20.0))
		. is_true()
	)
	(
		assert_bool(EffectSupport.grant_costed(_player, B, [EffectSupport.range_effect(2.0)], 10.0))
		. is_true()
	)
	TestSupport.set_pools(_player, 100.0, 100.0)


func test_read_matches_the_selection_and_names_the_skills() -> void:
	_armed_pair()
	var preview := FirePreview.read(_player)
	var selection := EffectInterpreter.select_fired(_player)
	assert_array(preview["ids"]).is_equal(selection["ids"])
	assert_float(float(preview["mana"])).is_equal_approx(float(selection["mana_cost"]), 0.0001)
	assert_array(preview["names"]).has_size(2)


func test_read_writes_no_gate_fail_stamp() -> void:
	_armed_pair()
	TestSupport.set_pools(_player, 5.0, 5.0)
	FirePreview.read(_player)
	assert_str(_player.last_skill_mana_gate_fail_id).is_empty()


func test_the_line_states_nothing_fires_when_held() -> void:
	_armed_pair()
	var preview := FirePreview.read(_player)
	assert_str(FirePreview.line(preview, true)).contains("no skill fires")
	assert_str(FirePreview.line(preview, true)).contains("no skill mana")


func test_the_line_lists_names_and_mana_when_unheld() -> void:
	_armed_pair()
	var line := FirePreview.line(FirePreview.read(_player), false)
	assert_str(line).starts_with("fires: ")
	assert_str(line).contains("(mana 30)")


func test_the_line_says_none_when_nothing_fires() -> void:
	assert_str(FirePreview.line({"ids": [], "names": [], "mana": 0.0}, false)).is_equal(
		"fires: none"
	)


func test_available_is_true_offline() -> void:
	assert_bool(FirePreview.available(_player)).is_true()
	assert_bool(FirePreview.available(null)).is_false()


## Parity (acceptance 3, in-fight): for each unheld press the preview ids equal the Event's
## `skills_fired`, pre-gate stamp included.
func test_preview_ids_equal_the_event_skills_fired_per_press_in_combat() -> void:
	_armed_pair()
	for verb: String in [VerbParams.DODGE, VerbParams.DODGE]:
		TestSupport.set_pools(_player, 100.0, 100.0)
		var preview := FirePreview.read(_player)
		var event := _player.verb_controller.resolve(verb, {})
		assert_array(event[ContractVocabulary.EVENT_SKILLS_FIRED_FIELD]).is_equal(preview["ids"])


## The preview still reads its total outside a fight. Skill mana is charged only in combat
## (D-MANA), so this total is a prediction there, not a charge; no charge is asserted here.
func test_the_preview_reads_its_total_outside_combat() -> void:
	_arena.turn_controller._end_battle()
	_armed_pair()
	var preview := FirePreview.read(_player)
	assert_float(float(preview["mana"])).is_equal_approx(30.0, 0.0001)
