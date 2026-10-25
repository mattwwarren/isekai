extends GdUnitTestSuite

## The downed afford-or-die re-check when the oracle's skills push lands (#784,
## R3.1, D-DOWNED, D-DEATH, D-SACRIFICE). Connected, a skill payment leaves the
## game's ledger alone — the oracle owns proficiency, so there is no predicted
## local subtraction — and `request_downed_action`'s own check therefore reads
## the pre-payment figure. When the oracle's `refresh.skills` lands a change,
## `OracleLink.proficiency_landed` reaches `Arena._on_proficiency_landed`, which
## re-runs `GameOverFlow._check_downed_afford_or_die` for that body on the
## authority: a body whose last payable skill was drained dies through the
## nothing-left door. A separate suite because `test_downed_panel.gd` sits near
## gdlint's `max-file-lines`. No test opens a real socket or reaches a model.

const TIDE := "skill:tide"
const EMBER := "skill:ember"
## Covers no ceiling option, so the skill is the only source.
const BARE_CEILING := 1.0

var _arena: Arena
var _player: PlayerActor
var _panel_frames: Array = []
var _recorder: LedgerSupport.PanelRecorder
var _seq := 0


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_seq = 0
	_panel_frames = []
	_recorder = LedgerSupport.PanelRecorder.new(_panel_frames)
	_recorder.attach()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	_recorder.detach()
	_arena.set_multiplayer_authority(1)
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_downed_body_that_paid_with_its_last_skill_dies_when_the_push_lands_at_zero() -> void:
	_connect()
	_fail_every_struggle()
	var cost := _player.downed_panel_params.struggle_skill_cost
	LedgerSupport.grant_skill(self, _player.actor_id, TIDE, cost)
	TestSupport.down_player(self, _player, BARE_CEILING)

	_pay_struggle_with(TIDE)

	# The bug state: the frame went out, the ledger still holds the pre-payment
	# figure, and the post-spend check found the skill payable.
	assert_int(_panel_frames.size()).is_equal(1)
	assert_float(LedgerSupport.proficiency_of(_player.actor_id, TIDE)).is_equal(cost)
	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()

	_land([{"id": TIDE, "proficiency": 0.0}])

	assert_float(LedgerSupport.proficiency_of(_player.actor_id, TIDE)).is_equal(0.0)
	assert_bool(_player.is_downed).is_false()
	assert_bool(_player.is_dead).is_true()
	assert_int(_arena.game_over._dying_players.size()).is_equal(1)
	# The nothing-left door sends no frame of its own and keeps nothing.
	assert_int(_panel_frames.size()).is_equal(1)
	assert_array(Array(_player._pending_death_kept_skill_ids)).is_empty()
	assert_bool(_player._pending_death_bought_slot).is_false()
	assert_bool(_player._pending_death_was_let_go).is_false()


func test_a_push_that_leaves_something_payable_keeps_the_body_downed() -> void:
	_connect()
	_fail_every_struggle()
	LedgerSupport.grant_skill(
		self, _player.actor_id, TIDE, _player.downed_panel_params.struggle_skill_cost
	)
	LedgerSupport.grant_skill(self, _player.actor_id, EMBER, 12.0)
	TestSupport.down_player(self, _player, BARE_CEILING)
	_pay_struggle_with(TIDE)

	_land([{"id": TIDE, "proficiency": 0.0}, {"id": EMBER, "proficiency": 12.0}])

	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	assert_bool(panel.is_open()).is_true()


func test_a_push_that_raises_a_figure_keeps_the_body_downed() -> void:
	_connect()
	LedgerSupport.grant_skill(self, _player.actor_id, TIDE, 30.0)
	TestSupport.down_player(self, _player, BARE_CEILING)
	monitor_signals(OracleLink, false)

	_land([{"id": TIDE, "proficiency": 40.0}])

	await assert_signal(OracleLink).is_emitted("proficiency_landed", [_player.actor_id, 1])
	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()


func test_a_standing_body_is_untouched() -> void:
	_connect()
	LedgerSupport.grant_skill(self, _player.actor_id, TIDE, 30.0)

	_land([{"id": TIDE, "proficiency": 0.0}])

	assert_float(LedgerSupport.proficiency_of(_player.actor_id, TIDE)).is_equal(0.0)
	assert_bool(_player.is_downed).is_false()
	assert_bool(_player.is_dead).is_false()


func test_an_unheld_id_changes_nothing_and_kills_nobody() -> void:
	_connect()
	LedgerSupport.grant_skill(self, _player.actor_id, TIDE, 30.0)
	TestSupport.down_player(self, _player, BARE_CEILING)
	monitor_signals(OracleLink, false)

	_land([{"id": "skill:ghost", "proficiency": 0.0}])

	await assert_signal(OracleLink).is_not_emitted("proficiency_landed")
	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()


func test_a_frame_naming_a_body_this_game_does_not_host_is_silent() -> void:
	_connect()
	LedgerSupport.grant_skill(self, "player:elsewhere", TIDE, 30.0)
	LedgerSupport.grant_skill(self, _player.actor_id, TIDE, 30.0)
	TestSupport.down_player(self, _player, BARE_CEILING)

	_seq += 1
	OracleLink.receive_frame(
		LinkSupport.make_skills_refresh_frame(
			_seq, _arena.floor_index + 1, "player:elsewhere", [{"id": TIDE, "proficiency": 0.0}]
		)
	)

	assert_float(LedgerSupport.proficiency_of("player:elsewhere", TIDE)).is_equal(0.0)
	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()
	assert_int(_arena.game_over._dying_players.size()).is_equal(0)


## D-AUTH: a client copy never decides a death; the authority does.
func test_only_the_authority_re_checks() -> void:
	LedgerSupport.grant_skill(self, _player.actor_id, TIDE, 30.0)
	TestSupport.down_player(self, _player, BARE_CEILING)
	# Drained without the link, so nothing is emitted and the body is left
	# downed with nothing to pay with: the state a landed push leaves.
	SkillLedger.apply_proficiencies(_player.actor_id, [{"id": TIDE, "proficiency": 0.0}])
	assert_bool(_player.is_downed).is_true()

	_arena.set_multiplayer_authority(2)
	_arena._on_proficiency_landed(_player.actor_id, 1)
	assert_bool(_player.is_dead).is_false()
	assert_bool(_player.is_downed).is_true()

	_arena.set_multiplayer_authority(1)
	_arena._on_proficiency_landed(_player.actor_id, 1)
	assert_bool(_player.is_dead).is_true()


## The accepted one-round-trip window (#784 decision 20): between a connected
## skill payment and the oracle's push the ledger still shows the skill payable,
## so a second payment naming it is accepted. Closing the window would need a
## predicted local subtraction, which the oracle-owns-proficiency rule forbids;
## the oracle clamps the drained row at 0.0, so the second payment costs nothing
## more, and the re-check kills the body once the push lands.
func test_a_second_payment_in_the_window_is_accepted_and_the_push_then_kills() -> void:
	_connect()
	_fail_every_struggle()
	var cost := _player.downed_panel_params.struggle_skill_cost
	LedgerSupport.grant_skill(self, _player.actor_id, TIDE, cost)
	TestSupport.down_player(self, _player, BARE_CEILING)

	_pay_struggle_with(TIDE)
	_pay_struggle_with(TIDE)

	assert_int(_panel_frames.size()).is_equal(2)
	assert_float(LedgerSupport.proficiency_of(_player.actor_id, TIDE)).is_equal(cost)
	assert_bool(_player.is_downed).is_true()

	_land([{"id": TIDE, "proficiency": 0.0}])

	assert_bool(_player.is_dead).is_true()


## Offline the game subtracts its own ledger (and emits `skill_changed`) before
## the outcome applies, so a succeeding struggle stands the body up even when it
## spent the last of its skill. A `skill_changed` subscriber running the re-check
## would have killed this body.
func test_offline_a_last_skill_struggle_that_succeeds_stands_the_body_up() -> void:
	assert_bool(OracleLink.is_active()).is_false()
	_player.downed_panel_params.struggle_chance = 1.0
	var cost := _player.downed_panel_params.struggle_skill_cost
	LedgerSupport.grant_skill(self, _player.actor_id, TIDE, cost)
	TestSupport.down_player(self, _player, BARE_CEILING)
	monitor_signals(SkillLedger, false)

	_pay_struggle_with(TIDE)

	assert_float(LedgerSupport.proficiency_of(_player.actor_id, TIDE)).is_equal(0.0)
	await assert_signal(SkillLedger).is_emitted(
		"skill_changed", [_player.actor_id, any_dictionary()]
	)
	assert_bool(_player.is_downed).is_false()
	assert_bool(_player.is_dead).is_false()
	assert_float(_player.hp).is_greater(0.0)


## The re-check rides `proficiency_landed`, never `skill_changed`: the offline
## `sacrifice_skill` emits the latter too, before its own check.
func test_nothing_subscribes_to_skill_changed() -> void:
	var subscribers: Array = []
	for connection: Dictionary in SkillLedger.skill_changed.get_connections():
		var callable: Callable = connection["callable"]
		if not callable.get_object() is GdUnitSignalCollector:
			subscribers.append(callable)

	assert_array(subscribers).is_empty()


func _connect() -> void:
	var peer := LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	OracleLink.configure("http://oracle.invalid:8000", "world-1", "")
	assert_bool(OracleLink.is_active()).is_true()


## `struggle_chance_for` is `maxf(ratchet_floor, lowered)`, so both must be zero
## for the roll to fail (the `test_downed_let_go.gd` idiom).
func _fail_every_struggle() -> void:
	_player.downed_panel_params.struggle_chance = 0.0
	_player.downed_panel_params.ratchet_floor = 0.0


func _pay_struggle_with(skill_id: String) -> void:
	_arena.turn_controller.request_downed_action(
		_player.actor_id, "struggle", ContractLinkChecks.PAID_WITH_SKILL, skill_id
	)


## Delivers the oracle's push for this suite's body, one floor past the arena's
## so `Arena._on_refresh_requested` starts no re-fetch.
func _land(skills: Array) -> void:
	_seq += 1
	OracleLink.receive_frame(
		LinkSupport.make_skills_refresh_frame(
			_seq, _arena.floor_index + 1, _player.actor_id, skills
		)
	)
