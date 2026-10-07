extends GdUnitTestSuite

# A body's skill slots on the game side (RFC 0011 (proposed) B2): the `slots`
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
const VALID_DIR := "%s/fixtures/link_message/valid/%s"
const INVALID_DIR := "%s/fixtures/link_message/invalid/%s"

var _arena: Arena
var _player: PlayerActor
var _peer: TestSupport.StubPeer
var _panel_frames: Array = []
var _deaths: Array = []
var _slots_seen: Array = []
var _floors_seen: Array = []


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	_panel_frames = []
	_deaths = []
	_slots_seen = []
	_floors_seen = []
	EventSink.panel_resolved_submitted.connect(_record_panel)
	EventSink.death_submitted.connect(_record_death)
	OracleLink.slots_received.connect(_record_slots)
	OracleLink.refresh_requested.connect(_record_floor)
	_peer = TestSupport.StubPeer.new()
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
	assert_array(RunSlots.build_lines(by_actor, ACTOR)).is_equal([RunSlots.HELD_LINE % 2])

	RunSlots.store(by_actor, ACTOR, {"held": 2, "unlocked": true, "next_price": 30.0})
	assert_array(RunSlots.build_lines(by_actor, ACTOR)).is_equal(
		[RunSlots.HELD_LINE % 2, RunSlots.PRICE_LINE % 30.0]
	)
	assert_array(RunSlots.build_lines(by_actor, OTHER)).is_empty()


# --- The link ----------------------------------------------------------------


## The recorded fixture end to end: the link emits the body's slots once, the
## refresh it rides still fires, and the authority stores them for its body.
func test_the_recorded_slots_refresh_emits_slots_received_and_is_stored() -> void:
	_connect_link()

	_peer.deliver(_fixture(VALID_DIR, "54_refresh_with_slots.json"))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(_slots_seen).has_size(1)
	assert_str(str(_slots_seen[0][0])).is_equal(ACTOR)
	var slots: Dictionary = _slots_seen[0][1]
	assert_int(int(slots["held"])).is_equal(2)
	assert_bool(bool(slots["unlocked"])).is_true()
	assert_float(float(slots["next_price"])).is_equal_approx(30.0, 0.001)
	(
		assert_array(_floors_seen)
		. override_failure_message("slots ride along with the refresh; they do not replace it")
		. is_equal([3])
	)
	assert_int(RunSlots.held_for(_arena.run_state.body_slots, ACTOR)).is_equal(2)
	assert_bool(RunSlots.unlocked_for(_arena.run_state.body_slots, ACTOR)).is_true()


func test_a_floor_only_refresh_emits_no_slots() -> void:
	_connect_link()

	_peer.deliver(_refresh_frame(1, 3))
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_array(_slots_seen).is_empty()
	assert_array(_floors_seen).is_equal([3])


## Slots name one body, so a refresh carrying them with no `actor` is refused
## whole by the link's own validation, and nothing reaches the arena.
func test_a_slots_refresh_without_an_actor_is_refused_and_emits_nothing() -> void:
	var frame: Variant = _fixture(INVALID_DIR, "80_refresh_slots_without_actor.json")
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
	_connect_link()
	_peer.deliver(_fixture(VALID_DIR, "54_refresh_with_slots.json"))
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
	assert_str(screen._content.text).contains(RunSlots.HELD_LINE % 2)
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
	assert_str(screen._content.text).contains(RunSlots.HELD_LINE % 3)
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


# --- Keep-nothing deaths (RFC 0011 (proposed)) --------------------------------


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
	var params := _player.downed_panel_params
	params.downing_break_hijack_chance = 0.0
	params.downing_will_cost_base = _player.will_max
	params.downing_will_cost_cap = _player.will_max
	_player.hp_max = TestSupport.ROOMY_CEILING
	_player.hp = TestSupport.ROOMY_CEILING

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


func _connect_link() -> void:
	OracleLink.peer_factory = func() -> Variant: return _peer
	TestSupport.connect_oracle_link()


## A refresh shaped like `54_refresh_with_slots.json`, with `actor` and `slots`
## only when given: `TestSupport.make_taunt_refresh_frame` carries neither.
func _refresh_frame(seq: int, floor: int, actor := "", slots := {}) -> Dictionary:
	var payload := {"floor": floor}
	if not actor.is_empty():
		payload["actor"] = actor
	if not slots.is_empty():
		payload["slots"] = slots
	return {"type": "refresh", "seq": seq, "payload": payload}


func _fixture(dir_format: String, file_name: String) -> Dictionary:
	var doc: Variant = ContractLoader.read_json(
		dir_format % [ContractLoader.contract_dir(), file_name]
	)
	assert_bool(doc is Dictionary).override_failure_message("unreadable %s" % file_name).is_true()
	return doc if doc is Dictionary else {}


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


func _record_panel(payload: Dictionary) -> void:
	_panel_frames.append(payload)


func _record_death(payload: Dictionary) -> void:
	_deaths.append(payload)


func _record_slots(actor_id: String, slots: Dictionary) -> void:
	_slots_seen.append([actor_id, slots])


func _record_floor(floor: int) -> void:
	_floors_seen.append(floor)
