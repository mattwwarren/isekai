extends GdUnitTestSuite

# A body's skill slots on the game side (RFC 0011 B2): the `slots`
# object a refresh carries for one body, stored per body on
# `RunState.body_slots` by the authority, carried in the run snapshot, cleared
# when a death keeps nothing by any door, and never bought by a bot or scripted
# body. The rules live in the static `RunSlots`; absent means one held, locked.
# The build screen that shows them is `test_build_screen_slots.gd`.

## The fixture's own actor, so the recorded frame lands on this suite's body.
const ACTOR := "player:1"
const OTHER := "player:2"
const SEED := 20261006
const KILLER := "enemy:downer"
const KILLING_BLOW := 1.0e6
## A remote body's owner. Offline every request resolves to peer 1's body, so a
## second body moved off it is the joiner and the first stays the host.
const JOINER_PEER := 2
const UNLOCKED_THREE := {"held": 3, "unlocked": true, "next_price": 10.0}
## Fixture 53's own list, in the order its player named them: the bought keep a
## refused buy answers with one slot (#567).
const BOUGHT_NAMES := ["skill:answering-step", "skill:let-go"]
const PAYER := "skill:payer"
## Held 1, so a buy names exactly fixture 53's two ids, paid by a 10.0 payer.
const ONE_UNLOCKED := {"held": 1, "unlocked": true, "next_price": 10.0}
## Fixture 53's floor, which the oracle's post-death refresh names.
const ANSWER_FLOOR := 3

var _arena: Arena
var _player: PlayerActor
var _peer: LinkSupport.StubPeer
var _panel_frames: Array = []
var _deaths: Array = []
var _slots_seen: Array = []
var _ledger_at_slots: Array = []
var _floors_seen: Array = []


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	_panel_frames = []
	_deaths = []
	_slots_seen = []
	_ledger_at_slots = []
	_floors_seen = []
	EventSink.panel_resolved_submitted.connect(_record_panel)
	EventSink.death_submitted.connect(_record_death)
	OracleLink.slots_received.connect(_record_slots)
	OracleLink.slots_received.connect(_record_ledger_at_slots)
	OracleLink.refresh_requested.connect(_record_floor)
	_peer = LinkSupport.StubPeer.new()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_player = auto_free(TestSupport.make_player(ACTOR))
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


## The build screen rebuilds in place and frees on an idle frame, so two frames
## are spent here for the reason `test_taunt_card.gd` spends them. The link is
## reset before the idle check that would otherwise fail this suite for it.
func after_test() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	OracleLink.slots_received.disconnect(_record_slots)
	OracleLink.slots_received.disconnect(_record_ledger_at_slots)
	OracleLink.refresh_requested.disconnect(_record_floor)
	EventSink.panel_resolved_submitted.disconnect(_record_panel)
	EventSink.death_submitted.disconnect(_record_death)
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


# --- RunSlots ----------------------------------------------------------------


## Absent means one held, locked, and nothing to show: the default a body has
## before any `slots` object arrives (offline, or an oracle before A2).
func test_no_entry_reads_as_one_held_locked_with_no_lines() -> void:
	var by_actor := {}

	assert_bool(RunSlots.has_entry(by_actor, ACTOR)).is_false()
	assert_int(RunSlots.held_for(by_actor, ACTOR)).is_equal(1)
	assert_bool(RunSlots.unlocked_for(by_actor, ACTOR)).is_false()
	assert_float(RunSlots.next_price_for(by_actor, ACTOR)).is_equal_approx(0.0, 0.001)
	assert_array(RunSlots.build_lines(by_actor, ACTOR)).is_empty()


## JSON hands every number over as a float; the stored entry is typed, a copy of
## what it was given, and `store` says whether anything changed.
func test_store_normalises_json_numbers_and_reports_a_change() -> void:
	var by_actor := {}
	var incoming := {"held": 2.0, "unlocked": true, "next_price": 30}

	assert_bool(RunSlots.store(by_actor, ACTOR, incoming)).is_true()

	var entry: Dictionary = by_actor[ACTOR]
	assert_int(typeof(entry["held"])).is_equal(TYPE_INT)
	assert_int(typeof(entry["unlocked"])).is_equal(TYPE_BOOL)
	assert_int(typeof(entry["next_price"])).is_equal(TYPE_FLOAT)
	assert_int(RunSlots.held_for(by_actor, ACTOR)).is_equal(2)
	assert_bool(RunSlots.unlocked_for(by_actor, ACTOR)).is_true()
	assert_float(RunSlots.next_price_for(by_actor, ACTOR)).is_equal_approx(30.0, 0.001)
	incoming["held"] = 4
	assert_int(RunSlots.held_for(by_actor, ACTOR)).is_equal(2)
	(
		assert_bool(
			RunSlots.store(by_actor, ACTOR, {"held": 2, "unlocked": true, "next_price": 30.0})
		)
		. override_failure_message("an identical entry was reported as a change")
		. is_false()
	)
	assert_bool(RunSlots.store(by_actor, ACTOR, UNLOCKED_THREE)).is_true()
	assert_int(RunSlots.held_for(by_actor, ACTOR)).is_equal(3)


func test_clear_erases_one_body_only() -> void:
	var by_actor := {}
	RunSlots.store(by_actor, ACTOR, UNLOCKED_THREE)
	RunSlots.store(by_actor, OTHER, UNLOCKED_THREE)

	RunSlots.clear(by_actor, ACTOR)

	assert_bool(RunSlots.has_entry(by_actor, ACTOR)).is_false()
	assert_bool(RunSlots.has_entry(by_actor, OTHER)).is_true()
	assert_int(RunSlots.held_for(by_actor, ACTOR)).is_equal(1)


## `next_price` is meaningful only when unlocked and below five (the contract's
## own description, R1): hidden when locked and hidden at five.
func test_the_price_shows_only_when_unlocked_and_under_five() -> void:
	var cases := [
		[{"held": 2, "unlocked": true, "next_price": 30.0}, true],
		[{"held": 4, "unlocked": true, "next_price": 70.0}, true],
		[{"held": 2, "unlocked": false, "next_price": 30.0}, false],
		[{"held": 5, "unlocked": true, "next_price": 99.0}, false],
		[{"held": 6, "unlocked": true, "next_price": 99.0}, false],
		[{}, false],
	]
	for entry: Array in cases:
		(
			assert_bool(RunSlots.price_shown(entry[0]))
			. override_failure_message("price_shown(%s)" % str(entry[0]))
			. is_equal(entry[1])
		)


func test_build_lines_name_the_held_slots_and_the_price_only_when_shown() -> void:
	var by_actor := {}
	RunSlots.store(by_actor, ACTOR, {"held": 2, "unlocked": false, "next_price": 30.0})
	assert_array(RunSlots.build_lines(by_actor, ACTOR)).is_equal([RunSlots.held_line(2)])

	RunSlots.store(by_actor, ACTOR, {"held": 2, "unlocked": true, "next_price": 30.0})
	assert_array(RunSlots.build_lines(by_actor, ACTOR)).is_equal(
		[RunSlots.held_line(2), RunSlots.PRICE_LINE % 30.0]
	)
	assert_array(RunSlots.build_lines(by_actor, OTHER)).is_empty()


func test_held_line_picks_the_singular_or_plural_form() -> void:
	assert_str(RunSlots.held_line(1)).is_equal("If you die, you can keep 1 skill")
	assert_str(RunSlots.held_line(2)).is_equal("If you die, you can keep 2 skills")
	assert_str(RunSlots.held_line(5)).is_equal("If you die, you can keep 5 skills")


## `store` clamps held to at least one, so a zero from the oracle shows the
## singular line rather than "keep 0 skills".
func test_a_zero_held_clamps_to_one_and_reads_singular() -> void:
	var by_actor := {}
	RunSlots.store(by_actor, ACTOR, {"held": 0, "unlocked": false, "next_price": 0.0})
	assert_array(RunSlots.build_lines(by_actor, ACTOR)).is_equal(
		["If you die, you can keep 1 skill"]
	)


# --- The link ----------------------------------------------------------------


## The recorded fixture end to end: the link emits the body's slots once, the
## refresh it rides still fires, and the authority stores them for its body.
func test_the_recorded_slots_refresh_emits_slots_received_and_is_stored() -> void:
	LinkSupport.connect_oracle_link(_peer)

	var recorded := ContractFixtures.link_message_fixture(
		self, "valid", "54_refresh_with_slots.json"
	)
	_peer.deliver(recorded)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(_slots_seen).has_size(1)
	assert_str(str(_slots_seen[0][0])).is_equal(ACTOR)
	var slots: Dictionary = _slots_seen[0][1]
	var recorded_slots: Dictionary = recorded["payload"]["slots"]
	assert_int(int(slots["held"])).is_equal(2)
	assert_bool(bool(slots["unlocked"])).is_true()
	assert_float(float(slots["next_price"])).is_equal_approx(
		float(recorded_slots["next_price"]), 0.001
	)
	(
		assert_array(_floors_seen)
		. override_failure_message("slots ride along with the refresh; they do not replace it")
		. is_equal([3])
	)
	assert_int(RunSlots.held_for(_arena.run_state.body_slots, ACTOR)).is_equal(2)
	assert_bool(RunSlots.unlocked_for(_arena.run_state.body_slots, ACTOR)).is_true()


func test_a_floor_only_refresh_emits_no_slots() -> void:
	LinkSupport.connect_oracle_link(_peer)

	_peer.deliver(_refresh_frame(1, 3))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(_slots_seen).is_empty()
	assert_array(_floors_seen).is_equal([3])


## Slots name one body, so a refresh carrying them with no `actor` is refused
## whole by the link's own validation, and nothing reaches the arena.
func test_a_slots_refresh_without_an_actor_is_refused_and_emits_nothing() -> void:
	var frame: Variant = ContractFixtures.link_message_fixture(
		self, "invalid", "80_refresh_slots_without_actor.json"
	)
	var errors := ContractLoader.validate("link_message", frame)
	assert_array(errors).is_not_empty()

	await (
		assert_error(func() -> void: OracleLink.receive_frame(frame))
		. is_push_error("link: frame rejected: %s" % str(errors))
	)

	assert_array(_slots_seen).is_empty()
	assert_dict(_arena.run_state.body_slots).is_empty()


## A refresh that names the body but carries no `slots` leaves what is stored.
func test_a_refresh_without_slots_leaves_the_stored_entry_unchanged() -> void:
	LinkSupport.connect_oracle_link(_peer)
	_peer.deliver(
		ContractFixtures.link_message_fixture(self, "valid", "54_refresh_with_slots.json")
	)
	OracleLink.poll(TestSupport.LINK_TICK)
	var stored: Dictionary = _arena.run_state.body_slots.duplicate(true)
	var bare := _refresh_frame(9, 3, ACTOR)
	assert_array(ContractLoader.validate("link_message", bare)).is_empty()

	_peer.deliver(bare)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(_slots_seen).has_size(1)
	assert_dict(_arena.run_state.body_slots).is_equal(stored)


# --- The arena's handler -----------------------------------------------------


func test_the_authority_stores_a_hosted_bodys_slots_and_refreshes_its_screen() -> void:
	var screen := _build_screen()
	if screen == null:
		return
	screen._content.text = "stale"

	_arena._on_slots_received(ACTOR, {"held": 2, "unlocked": true, "next_price": 30.0})

	assert_int(RunSlots.held_for(_arena.run_state.body_slots, ACTOR)).is_equal(2)
	assert_str(screen._content.text).contains(RunSlots.held_line(2))
	assert_str(screen._content.text).contains(RunSlots.PRICE_LINE % 30.0)


## Mirrors `_on_vitals_received`: a frame naming a body this game does not host
## is dropped, not parked for a body that may never come.
func test_slots_for_a_body_no_one_hosts_store_nothing() -> void:
	_arena._on_slots_received("player:stranger", UNLOCKED_THREE)

	assert_dict(_arena.run_state.body_slots).is_empty()


## The skip-when-unchanged guard: an oracle that repeats `slots` on every
## refresh re-sends no snapshot and redraws nothing until a value moves.
func test_identical_slots_redraw_nothing_and_a_change_overwrites_and_redraws() -> void:
	var screen := _build_screen()
	if screen == null:
		return
	_arena._on_slots_received(ACTOR, {"held": 2, "unlocked": true, "next_price": 30.0})
	screen._content.text = "stale"

	_arena._on_slots_received(ACTOR, {"held": 2.0, "unlocked": true, "next_price": 30})

	(
		assert_str(screen._content.text)
		. override_failure_message("unchanged slots re-synced the run state")
		. is_equal("stale")
	)

	_arena._on_slots_received(ACTOR, UNLOCKED_THREE)

	assert_int(RunSlots.held_for(_arena.run_state.body_slots, ACTOR)).is_equal(3)
	assert_str(screen._content.text).contains(RunSlots.held_line(3))
	assert_str(screen._content.text).contains(RunSlots.PRICE_LINE % 10.0)


# --- The run snapshot --------------------------------------------------------


## A joining peer reads its own body's slots from the run snapshot, the path
## every other per-body run dictionary rides (D-JOIN); a new run starts empty.
func test_body_slots_round_trip_through_the_run_snapshot() -> void:
	RunSlots.store(_arena.run_state.body_slots, ACTOR, UNLOCKED_THREE)
	RunSlots.store(
		_arena.run_state.body_slots, OTHER, {"held": 1, "unlocked": false, "next_price": 0.0}
	)
	var copy: RunState = auto_free(RunState.new())

	copy.apply_snapshot(_arena.run_state.snapshot())

	assert_dict(copy.body_slots).is_equal(_arena.run_state.body_slots)
	assert_int(RunSlots.held_for(copy.body_slots, ACTOR)).is_equal(3)
	copy.start_run(SEED)
	assert_dict(copy.body_slots).is_empty()


func test_a_snapshot_without_body_slots_leaves_the_current_entries() -> void:
	var copy: RunState = auto_free(RunState.new())
	RunSlots.store(copy.body_slots, ACTOR, UNLOCKED_THREE)

	copy.apply_snapshot({"run_seed": SEED})

	assert_int(RunSlots.held_for(copy.body_slots, ACTOR)).is_equal(3)


# --- Keep-nothing deaths (RFC 0011) ------------------------------------------


## A let go naming nothing ends the body, and its slots end with it once the
## death beat settles.
func test_a_let_go_naming_nothing_clears_the_bodys_slots() -> void:
	_seed_slots(ACTOR)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_arena.turn_controller.request_downed_action(ACTOR, DownedResolver.LET_GO)
	assert_bool(_player.is_dead).is_true()
	await TestSupport.finish_death(self, _arena)

	assert_bool(RunSlots.has_entry(_arena.run_state.body_slots, ACTOR)).is_false()


## A let go that keeps a skill is not a keep-nothing death: the slots stay.
func test_a_let_go_keeping_a_skill_keeps_the_bodys_slots() -> void:
	_grant("skill:tide", 30.0)
	_seed_slots(ACTOR)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_arena.turn_controller.request_downed_action(
		ACTOR, DownedResolver.LET_GO, "", "", PackedStringArray(["skill:tide"])
	)
	assert_bool(_player.is_dead).is_true()
	await TestSupport.finish_death(self, _arena)

	assert_dict(_arena.run_state.body_slots[ACTOR]).is_equal(UNLOCKED_THREE)


## D-DOWNED's can't-pay fallthrough keeps nothing, so it clears the slots too.
func test_the_cant_pay_fallthrough_clears_the_bodys_slots() -> void:
	_seed_slots(ACTOR)
	_player.hp_max = 1.0

	_player.take_damage(KILLING_BLOW, KILLER)
	assert_bool(_player.is_dead).is_true()
	await TestSupport.finish_death(self, _arena)

	assert_bool(RunSlots.has_entry(_arena.run_state.body_slots, ACTOR)).is_false()


## D-RATCHET's death roll keeps nothing: bought slots are lost on a failed roll.
func test_the_ratchet_death_roll_clears_the_bodys_slots() -> void:
	_seed_slots(ACTOR)
	TestSupport.empty_will_on_next_downing(_player, 0.0)

	_player.take_damage(KILLING_BLOW, KILLER)
	assert_bool(_player.is_dead).is_true()
	assert_array(_player._pending_death_kept_skill_ids).is_empty()
	await TestSupport.finish_death(self, _arena)

	assert_bool(RunSlots.has_entry(_arena.run_state.body_slots, ACTOR)).is_false()


## Co-op: one body's keep-nothing death ends only that body's slots; the body
## still standing keeps its own, and the run goes on.
func test_a_keep_nothing_death_in_co_op_clears_only_the_dead_bodys_slots() -> void:
	var second: PlayerActor = auto_free(TestSupport.make_player(OTHER))
	second.owner_peer_id = JOINER_PEER
	_arena.actors.add_child(second, true)
	_seed_slots(ACTOR)
	_seed_slots(OTHER)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_arena.turn_controller.request_downed_action(ACTOR, DownedResolver.LET_GO)
	await TestSupport.finish_death(self, _arena)

	assert_bool(_arena.run_state.is_active()).is_true()
	assert_bool(RunSlots.has_entry(_arena.run_state.body_slots, ACTOR)).is_false()
	assert_dict(_arena.run_state.body_slots[OTHER]).is_equal(UNLOCKED_THREE)


# --- Bodies that never buy (D-ASK, R4) ---------------------------------------


## The full-run bot's only downed answer is struggle, slots or none: it never
## lets go, so it never names a kept skill and never buys.
func test_a_downed_bot_with_unlocked_slots_struggles_and_never_lets_go() -> void:
	_seed_slots(ACTOR)
	_assert_bot_struggles()


func test_a_downed_bot_with_no_slots_struggles_and_never_lets_go() -> void:
	_assert_bot_struggles()


## A bot whose body has nothing left to pay with dies keeping nothing: its
## death frame has no `kept_skills` and no `bought_slot`.
func test_a_bot_with_unlocked_slots_and_nothing_payable_keeps_nothing() -> void:
	_seed_slots(ACTOR)
	_assert_bot_dies_keeping_nothing()


func test_a_bot_with_no_slots_and_nothing_payable_keeps_nothing() -> void:
	_assert_bot_dies_keeping_nothing()


## The `play_driver --downed-options=let_go` route under `--skip-intro`: the
## panel's let go keeps exactly one skill and the frame never buys a slot, even
## for a body holding three slots with buying unlocked. Since B1b the route also
## presses the keep key after parking the payer row on the skill, which names it
## on the keep row a held-3 body is shown (and is a no-op for one slot).
func test_a_scripted_let_go_with_unlocked_slots_keeps_exactly_one() -> void:
	_seed_slots(ACTOR)
	await _assert_scripted_let_go_keeps_one()


func test_a_scripted_let_go_with_no_slots_keeps_exactly_one() -> void:
	await _assert_scripted_let_go_keeps_one()


func _assert_bot_struggles() -> void:
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.quit_on_finish = false
	bot.actor = _player
	bot._arena = _arena
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	bot._play_frame()

	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[0]["option"])).is_equal(DownedResolver.STRUGGLE)
	assert_array(_deaths).is_empty()
	assert_bool(_player.is_dead).is_false()


func _assert_bot_dies_keeping_nothing() -> void:
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.quit_on_finish = false
	bot.actor = _player
	bot._arena = _arena
	_player.hp_max = 1.0
	_player.take_damage(KILLING_BLOW, KILLER)
	assert_bool(_player.is_dead).is_true()

	bot._play_frame()

	assert_array(_panel_frames).is_empty()
	assert_int(_deaths.size()).is_equal(1)
	var frame: Dictionary = _deaths[0]
	assert_bool(frame.has(ContractLinkChecks.KEPT_SKILLS_FIELD)).is_false()
	assert_bool(frame.has(ContractLinkChecks.BOUGHT_SLOT_FIELD)).is_false()
	assert_array(ContractLoader.validate("death", frame)).is_empty()


func _assert_scripted_let_go_keeps_one() -> void:
	GameBootstrap.suppress_intro = true
	for skill_id: String in ["skill:tide", "skill:ember", "skill:stone"]:
		_grant(skill_id, 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)
	var panel := _player.screens.downed_panel()
	assert_object(panel).is_not_null()
	if panel == null:
		return
	panel._process(0.0)

	(
		panel
		. source_button_for(
			DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:tide")
		)
		. pressed
		. emit()
	)
	var keep_key := InputEventKey.new()
	keep_key.pressed = true
	keep_key.physical_keycode = DownedPanel.KEEP_KEY
	panel._unhandled_input(keep_key)
	panel.button_for(DownedResolver.LET_GO).pressed.emit()

	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[0]["option"])).is_equal(DownedResolver.LET_GO)
	assert_int(_deaths.size()).is_equal(1)
	var frame: Dictionary = _deaths[0]
	assert_array(frame[ContractLinkChecks.KEPT_SKILLS_FIELD]).is_equal(["skill:tide"])
	assert_bool(frame.has(ContractLinkChecks.BOUGHT_SLOT_FIELD)).is_false()
	assert_array(ContractLoader.validate("death", frame)).is_empty()
	await TestSupport.finish_death(self, _arena)
	assert_array(SkillLedger.skills_for(ACTOR)).has_size(1)


# --- A refused buy (#567) ----------------------------------------------------


## The exact match: a bought death the oracle has acked, then the first slots
## refresh for that body, whose `held` is below the named count. Whatever came
## before the ack, and a refresh with no slots after it, prune nothing. The
## reconcile runs before `slots_received` fires, so every subscriber reads the
## settled ledger.
func test_a_refused_buy_forgets_the_extra_skill_once_the_death_is_acked() -> void:
	LinkSupport.connect_oracle_link(_peer)
	_grant_pair(ACTOR)
	var death_seq := _send_bought_death()
	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(1, death_seq))

	LinkSupport.deliver_frame(_peer, _refresh_frame(2, ANSWER_FLOOR))

	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))
	assert_bool(OracleLink._bought_keeps.has(ACTOR)).is_true()

	_deliver_slots(3, ACTOR, 1)

	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(["skill:answering-step"]))
	assert_bool(OracleLink._bought_keeps.has(ACTOR)).is_false()
	assert_array(_slots_seen).has_size(1)
	(
		assert_array(_ledger_at_slots)
		. override_failure_message("slots_received fired before the ledger was reconciled")
		. is_equal([1])
	)


## R1: an accepted buy (`held` equal to the count) or a game whose own count was
## stale-low (`held` above it) forgets nothing, and the answer consumes the
## record, so a later refusal-shaped refresh finds nothing to act on.
func test_an_answer_at_or_above_the_named_count_forgets_nothing_and_consumes_the_record() -> void:
	LinkSupport.connect_oracle_link(_peer)
	_grant_pair(ACTOR)
	var seq := 0
	for held: int in [2, 3, 5]:
		var death_seq := _send_bought_death()
		seq += 1
		LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(seq, death_seq))
		if held == 2:
			var accepted := ContractFixtures.link_message_fixture(
				self, "valid", "54_refresh_with_slots.json"
			)
			seq = maxi(seq, int(accepted["seq"]))
			LinkSupport.deliver_frame(_peer, accepted)
		else:
			seq += 1
			_deliver_slots(seq, ACTOR, held)

		(
			assert_array(_ledger_ids(ACTOR))
			. override_failure_message("held %d forgot a skill" % held)
			. is_equal(PackedStringArray(BOUGHT_NAMES))
		)
		assert_bool(OracleLink._bought_keeps.has(ACTOR)).is_false()

		seq += 1
		_deliver_slots(seq, ACTOR, 1)

		(
			assert_array(_ledger_ids(ACTOR))
			. override_failure_message("a consumed record answered again after held %d" % held)
			. is_equal(PackedStringArray(BOUGHT_NAMES))
		)


## R1: a body with no bought death on record is never trimmed, whether it never
## sent one, sent an ordinary death, had a later ordinary death erase the record,
## or died offline where nothing is recorded at all.
func test_a_refresh_with_no_bought_death_on_record_forgets_nothing() -> void:
	LinkSupport.connect_oracle_link(_peer)
	_grant_pair(ACTOR)

	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(1, 999))
	_deliver_slots(2, ACTOR, 1)
	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))

	var plain: Dictionary = (
		ContractFixtures
		. link_message_fixture(self, "valid", "37_death_keeps_a_skill.json")["payload"]
	)
	assert_bool(EventSink.submit_death(plain)).is_true()
	OracleLink.poll(TestSupport.LINK_TICK)
	LinkSupport.deliver_frame(
		_peer, LinkSupport.make_ack_frame(3, _sent_seq(ContractLinkChecks.TYPE_DEATH))
	)
	_deliver_slots(4, ACTOR, 1)
	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))
	assert_dict(OracleLink._bought_keeps).is_empty()

	_send_bought_death()
	assert_bool(OracleLink._bought_keeps.has(ACTOR)).is_true()
	assert_bool(EventSink.submit_death(plain)).is_true()
	OracleLink.poll(TestSupport.LINK_TICK)
	LinkSupport.deliver_frame(
		_peer, LinkSupport.make_ack_frame(5, _sent_seq(ContractLinkChecks.TYPE_DEATH))
	)
	_deliver_slots(6, ACTOR, 1)
	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))
	assert_dict(OracleLink._bought_keeps).is_empty()

	OracleLink.configure("", TestSupport.ORACLE_WORLD, "")
	assert_bool(EventSink.submit_death(_bought_death_payload(ACTOR, BOUGHT_NAMES))).is_true()
	assert_bool(OracleLink.is_active()).is_false()
	assert_dict(OracleLink._bought_keeps).is_empty()


## R1: until a watermark covers the death's seq, the oracle may not have applied
## it, so a slots refresh is not its answer: one before any ack, one after an ack
## just short of it, and one after a hello just short of it all prune nothing.
## The record survives each, and a hello covering it settles it as an ack does.
func test_a_refresh_the_death_is_not_acked_for_forgets_nothing() -> void:
	LinkSupport.connect_oracle_link(_peer)
	_grant_pair(ACTOR)
	var death_seq := _send_bought_death()

	_deliver_slots(1, ACTOR, 1)
	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))

	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(2, death_seq - 1))
	_deliver_slots(3, ACTOR, 1)
	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))

	var short_hello := LinkSupport.make_hello_frame(4)
	short_hello["payload"]["last_ack"] = death_seq - 1
	LinkSupport.deliver_frame(_peer, short_hello)
	_deliver_slots(5, ACTOR, 1)
	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))
	assert_bool(OracleLink._bought_keeps.has(ACTOR)).is_true()

	var covering_hello := LinkSupport.make_hello_frame(6)
	covering_hello["payload"]["last_ack"] = death_seq
	LinkSupport.deliver_frame(_peer, covering_hello)
	_deliver_slots(7, ACTOR, 1)
	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(["skill:answering-step"]))


## R1 and co-op: a record is one body's, so another body's refresh never answers
## it, even when that body holds the same ids, and each body's own answer trims
## only that body.
func test_each_body_is_answered_only_by_its_own_refresh() -> void:
	LinkSupport.connect_oracle_link(_peer)
	_grant_pair(ACTOR)
	_grant_pair(OTHER)
	var death_seq := _send_bought_death(ACTOR)
	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(1, death_seq))

	_deliver_slots(2, OTHER, 1)

	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))
	assert_array(_ledger_ids(OTHER)).is_equal(PackedStringArray(BOUGHT_NAMES))
	assert_bool(OracleLink._bought_keeps.has(ACTOR)).is_true()

	var other_seq := _send_bought_death(OTHER)
	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(3, other_seq))
	_deliver_slots(4, OTHER, 1)

	assert_array(_ledger_ids(OTHER)).is_equal(PackedStringArray(["skill:answering-step"]))
	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))
	assert_bool(OracleLink._bought_keeps.has(ACTOR)).is_true()

	_deliver_slots(5, ACTOR, 2)

	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))
	assert_bool(OracleLink._bought_keeps.has(ACTOR)).is_false()


## A dropped socket keeps the record: the death is replayed under its own seq,
## the replay's answer trims once, and a skill granted again afterwards is not
## trimmed by a duplicate answer.
func test_a_death_replayed_after_a_dropped_socket_reconciles_once() -> void:
	LinkSupport.connect_oracle_link(_peer)
	_grant_pair(ACTOR)
	var death_seq := _send_bought_death()

	_peer = LinkSupport.reconnect_link(_peer)

	assert_int(_sent_seq(ContractLinkChecks.TYPE_DEATH)).is_equal(death_seq)
	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(1, death_seq))
	_deliver_slots(2, ACTOR, 1)
	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(["skill:answering-step"]))

	_grant("skill:let-go", 12.0)
	_deliver_slots(3, ACTOR, 1)

	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))


## A5: the newest death for a body supersedes its record, so the answer trims
## what the newer death named, never what an older one did.
func test_a_newer_death_supersedes_the_pending_record() -> void:
	LinkSupport.connect_oracle_link(_peer)
	_grant_pair(ACTOR)
	(
		assert_bool(
			SkillLedger.apply_grant(
				ACTOR, TestSupport.make_skill({"id": "skill:extra", "proficiency": 8.0})
			)
		)
		. is_true()
	)
	_send_bought_death()
	var newer_seq := _send_bought_death(ACTOR, ["skill:answering-step", "skill:extra"])
	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(1, newer_seq))

	_deliver_slots(2, ACTOR, 1)

	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))


## A new link is a new world (`configure` runs `shutdown`, as a scene reload
## does through `GameBootstrap`): a record from the old one answers nothing.
func test_reconfiguring_the_link_clears_the_pending_record() -> void:
	LinkSupport.connect_oracle_link(_peer)
	_grant_pair(ACTOR)
	_send_bought_death()

	_peer = LinkSupport.StubPeer.new()
	LinkSupport.connect_oracle_link(_peer)

	assert_dict(OracleLink._bought_keeps).is_empty()
	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(1, 999))
	_deliver_slots(2, ACTOR, 1)
	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))


## End to end through the real bought let go, on its common path: the oracle's
## answer lands before the death beat settles. The frame the game reports is
## fixture 53's shape, the extra skill goes on the answer, and settle's own keep
## then drops only the unnamed payer.
func test_a_refused_buy_through_the_real_let_go_is_forgotten_before_the_beat_settles() -> void:
	var death_seq := _let_go_buying_a_slot()

	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(1, death_seq))
	_deliver_slots(2, ACTOR, 1)

	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(["skill:answering-step", PAYER]))
	assert_array(Array(_player._pending_death_kept_skill_ids)).is_equal(BOUGHT_NAMES)

	await TestSupport.finish_death(self, _arena)

	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(["skill:answering-step"]))


## The record lives on the `OracleLink` autoload, not on the arena or its run:
## an answer landing after the beat settled, the run ended and the sending arena
## was freed still reconciles. (A production reload goes through `configure`,
## which clears the record; that is the reconfigure case.)
func test_the_answer_still_reconciles_after_the_beat_settled_and_the_arena_is_gone() -> void:
	var death_seq := _let_go_buying_a_slot()
	await TestSupport.finish_death(self, _arena)
	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(BOUGHT_NAMES))
	var bodies: Array[PlayerActor] = [_player]
	TestSupport.relaunch_run(self, bodies)
	_arena.queue_free()
	await get_tree().process_frame

	LinkSupport.deliver_frame(_peer, LinkSupport.make_ack_frame(1, death_seq))
	_deliver_slots(2, ACTOR, 1)

	assert_array(_ledger_ids(ACTOR)).is_equal(PackedStringArray(["skill:answering-step"]))


## A refresh shaped like `54_refresh_with_slots.json`, with `actor` and `slots`
## only when given: `LinkSupport.make_taunt_refresh_frame` carries neither.
func _refresh_frame(seq: int, floor: int, actor := "", slots := {}) -> Dictionary:
	var payload := {"floor": floor}
	if not actor.is_empty():
		payload["actor"] = actor
	if not slots.is_empty():
		payload["slots"] = slots
	return {"type": "refresh", "seq": seq, "payload": payload}


func _build_screen() -> BuildScreen:
	var screen := _player.screens.build_screen()
	(
		assert_object(screen)
		. override_failure_message("the local body has no build screen")
		. is_not_null()
	)
	return screen


func _seed_slots(actor_id: String) -> void:
	RunSlots.store(_arena.run_state.body_slots, actor_id, UNLOCKED_THREE)


func _grant(skill_id: String, proficiency: float) -> void:
	var skill := TestSupport.make_skill({"id": skill_id, "proficiency": proficiency})
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()


## `_grant` for any body: both `BOUGHT_NAMES`, the first held deeper.
func _grant_pair(actor: String) -> void:
	for pair: Array in [[BOUGHT_NAMES[0], 30.0], [BOUGHT_NAMES[1], 12.0]]:
		var skill := TestSupport.make_skill({"id": pair[0], "proficiency": pair[1]})
		assert_bool(SkillLedger.apply_grant(actor, skill)).is_true()


## The body's ledger ids in ledger order; a sibling of `test_downed_let_go.gd`'s,
## taking the actor because two bodies are in play here.
func _ledger_ids(actor: String) -> PackedStringArray:
	var ids := PackedStringArray()
	for skill: Dictionary in SkillLedger.skills_for(actor):
		ids.append(String(skill["id"]))
	return ids


## The oracle's post-death answer for one body: fixture 54's shape with `held`
## set, held to the contract before it goes in.
func _deliver_slots(seq: int, actor: String, held: int) -> void:
	var slots: Dictionary = (
		ContractFixtures
		. link_message_fixture(self, "valid", "54_refresh_with_slots.json")["payload"]["slots"]
	)
	slots["held"] = held
	var frame := _refresh_frame(seq, ANSWER_FLOOR, actor, slots)
	assert_array(ContractLoader.validate("link_message", frame)).is_empty()
	LinkSupport.deliver_frame(_peer, frame)


## Fixture 53's death payload, for `actor`, naming `named`.
func _bought_death_payload(actor: String, named: Array) -> Dictionary:
	var recorded := ContractFixtures.link_message_fixture(
		self, "valid", "53_death_keeps_two_with_bought_slot.json"
	)
	var payload: Dictionary = recorded["payload"]
	payload["actor"] = actor
	payload[ContractLinkChecks.KEPT_SKILLS_FIELD] = named.duplicate()
	return payload


## Reports a bought death the way `GameOverFlow` does, lets the link send it, and
## returns the seq it went out under.
func _send_bought_death(actor := ACTOR, named: Array = BOUGHT_NAMES) -> int:
	assert_bool(EventSink.submit_death(_bought_death_payload(actor, named))).is_true()
	OracleLink.poll(TestSupport.LINK_TICK)
	return _sent_seq(ContractLinkChecks.TYPE_DEATH)


## The seq of the last frame of `type_name` sent on the current peer. Only the
## seq: the sent frame is the link's stamped copy, not what the game reported.
func _sent_seq(type_name: String) -> int:
	var frames := LinkSupport.sent_of_type(_peer, type_name)
	assert_array(frames).override_failure_message("no %s was sent" % type_name).is_not_empty()
	return int(frames[-1]["seq"]) if not frames.is_empty() else -1


## The real bought let go on a live link: the body holds both `BOUGHT_NAMES` and
## a payer, one slot with buying unlocked, and names the two. Asserts the death
## frame the game reported is fixture 53's shape, and returns the seq the link
## sent it under.
func _let_go_buying_a_slot() -> int:
	_grant(BOUGHT_NAMES[0], 30.0)
	_grant(BOUGHT_NAMES[1], 12.0)
	_grant(PAYER, 10.0)
	RunSlots.store(_arena.run_state.body_slots, ACTOR, ONE_UNLOCKED)
	LinkSupport.connect_oracle_link(_peer)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING, KILLER)

	_arena.turn_controller.request_downed_action(
		ACTOR,
		DownedResolver.LET_GO,
		ContractLinkChecks.PAID_WITH_DEFAULT,
		"",
		PackedStringArray(BOUGHT_NAMES),
		true
	)

	assert_bool(_player.is_dead).is_true()
	assert_int(_deaths.size()).is_equal(1)
	var frame: Dictionary = _deaths[0] if not _deaths.is_empty() else {}
	assert_array(ContractLoader.validate("death", frame)).is_empty()
	assert_array(frame.get(ContractLinkChecks.KEPT_SKILLS_FIELD, [])).is_equal(BOUGHT_NAMES)
	assert_bool(frame.get(ContractLinkChecks.BOUGHT_SLOT_FIELD, false)).is_true()
	var recorded := ContractFixtures.link_message_fixture(
		self, "valid", "53_death_keeps_two_with_bought_slot.json"
	)
	var expected_keys: Array = (recorded["payload"] as Dictionary).keys()
	expected_keys.sort()
	var keys := frame.keys()
	keys.sort()
	assert_array(keys).is_equal(expected_keys)
	OracleLink.poll(TestSupport.LINK_TICK)
	return _sent_seq(ContractLinkChecks.TYPE_DEATH)


func _record_panel(payload: Dictionary) -> void:
	_panel_frames.append(payload)


func _record_death(payload: Dictionary) -> void:
	_deaths.append(payload)


func _record_slots(actor_id: String, slots: Dictionary) -> void:
	_slots_seen.append([actor_id, slots])


## What the body's ledger held when `slots_received` fired: the reconcile has to
## have run before any subscriber reads it.
func _record_ledger_at_slots(actor_id: String, _slots: Dictionary) -> void:
	_ledger_at_slots.append(SkillLedger.skills_for(actor_id).size())


func _record_floor(floor: int) -> void:
	_floors_seen.append(floor)
