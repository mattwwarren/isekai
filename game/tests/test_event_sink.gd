extends GdUnitTestSuite

# Every Event the game emits is validated against the same contract the oracle
# validates against, on the way in. An Event that would not survive the round
# trip never reaches the buffer, because the drift has to be loud.


func before_test() -> void:
	EventSink.clear()


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_valid_event_is_accepted() -> void:
	assert_bool(EventSink.submit(TestSupport.make_event())).is_true()
	assert_array(EventSink.events()).has_size(1)


func test_a_malformed_event_is_rejected_and_never_buffered() -> void:
	var broken := TestSupport.make_event({"verb": "flourish"})
	(
		assert_bool(EventSink.submit(broken))
		. override_failure_message("an off-contract verb must not reach the buffer")
		. is_false()
	)
	assert_array(EventSink.events()).is_empty()


func test_a_missing_ctx_field_is_rejected() -> void:
	var ctx := TestSupport.make_ctx()
	ctx.erase("telegraph_tier")
	assert_bool(EventSink.submit(TestSupport.make_event({"ctx": ctx}))).is_false()
	assert_array(EventSink.events()).is_empty()


func test_every_buffered_event_validates() -> void:
	for index in 5:
		EventSink.submit(TestSupport.make_event({"id": "event-%d" % index}))
	for event in EventSink.events():
		(
			assert_array(ContractLoader.validate("event", event))
			. override_failure_message("buffered %s is off-contract" % str(event.get("id")))
			. is_empty()
		)


func test_the_ring_buffer_drops_the_oldest() -> void:
	var overflow := EventSink.RING_SIZE + 10
	for index in overflow:
		EventSink.submit(TestSupport.make_event({"id": "event-%d" % index}))
	var events := EventSink.events()
	assert_array(events).has_size(EventSink.RING_SIZE)
	assert_str(events[0]["id"]).is_equal("event-10")
	assert_str(events[-1]["id"]).is_equal("event-%d" % (overflow - 1))


func test_play_events_line_reports_the_total_and_verb_outcome_counts() -> void:
	EventSink.submit(TestSupport.make_event({"id": "first", "verb": "observe"}))
	EventSink.submit(TestSupport.make_event({"id": "second", "verb": "dodge"}))
	EventSink.submit(TestSupport.make_event({"id": "third", "verb": "observe"}))

	assert_str(EventSink.play_events_line()).is_equal(
		'PLAY_EVENTS total=3 verbs={ "observe/success": 2, "dodge/success": 1 }'
	)


func test_panel_resolved_log_line_names_the_payer_and_cost() -> void:
	var payload := {
		"actor": "player:1",
		"option": "struggle",
		"outcome": "success",
		"cost": 8.0,
		"paid_with": "hp_max",
	}
	var line := EventSink.panel_resolved_log_line(payload)
	assert_str(line).is_equal(
		(
			"panel_resolved: %s %s %s paid_with=%s cost=%s"
			% [
				payload["actor"],
				payload["option"],
				payload["outcome"],
				payload["paid_with"],
				payload["cost"]
			]
		)
	)


func test_panel_resolved_log_line_defaults_the_payer_when_paid_with_is_absent() -> void:
	var payload := {
		"actor": "player:1",
		"option": "struggle",
		"outcome": "success",
		"cost": 8.0,
	}
	var line := EventSink.panel_resolved_log_line(payload)
	assert_str(line).contains("paid_with=%s" % ContractLinkChecks.PAID_WITH_DEFAULT)


func test_panel_resolved_log_line_names_the_skill_when_paid_with_a_skill() -> void:
	var payload := {
		"actor": "player:1",
		"option": "struggle",
		"outcome": "success",
		"cost": 8.0,
		"paid_with": "skill",
		"skill_id": "skill:answering-step",
	}
	var line := EventSink.panel_resolved_log_line(payload)
	assert_str(line).ends_with("skill_id=skill:answering-step")


func test_panel_resolved_log_line_omits_skill_id_when_paid_with_a_scar() -> void:
	var payload := {
		"actor": "player:1",
		"option": "aggress",
		"outcome": "partial",
		"cost": 1.0,
		"paid_with": "scar",
	}
	var line := EventSink.panel_resolved_log_line(payload)
	assert_str(line).not_contains("skill_id")


func test_panel_resolved_log_line_omits_the_payer_for_a_let_go() -> void:
	var payload := {
		"actor": "player:1",
		"option": DownedResolver.LET_GO,
		"outcome": "success",
		"cost": 0.0,
	}
	var line := EventSink.panel_resolved_log_line(payload)
	assert_str(line).not_contains("paid_with")
	assert_str(line).is_equal("panel_resolved: player:1 let_go success cost=0.0")


func test_death_log_line_names_the_killer() -> void:
	var payload := {"actor": "player:1", "killer": "npc:persona:3:0"}
	var line := EventSink.death_log_line(payload)
	assert_str(line).is_equal("death: player:1 killed by npc:persona:3:0")


func test_death_log_line_names_the_kept_skills_when_present() -> void:
	var payload := {
		"actor": "player:1",
		"killer": "npc:persona:3:0",
		ContractLinkChecks.KEPT_SKILLS_FIELD: ["skill:answering-step"],
	}
	var line := EventSink.death_log_line(payload)
	assert_str(line).ends_with("%s=skill:answering-step" % ContractLinkChecks.KEPT_SKILLS_FIELD)


## Several ids are joined, not handed to `%` as an array — which would read the
## array as the format arguments rather than as one value.
func test_death_log_line_joins_several_kept_skills() -> void:
	var payload := {
		"actor": "player:1",
		"killer": "npc:persona:3:0",
		ContractLinkChecks.KEPT_SKILLS_FIELD: ["skill:a", "skill:b"],
	}
	var line := EventSink.death_log_line(payload)
	assert_str(line).is_equal(
		(
			"death: player:1 killed by npc:persona:3:0 %s=skill:a,skill:b"
			% ContractLinkChecks.KEPT_SKILLS_FIELD
		)
	)


func test_death_log_line_omits_kept_skills_when_absent() -> void:
	var payload := {"actor": "player:1", "killer": "npc:persona:3:0"}
	var line := EventSink.death_log_line(payload)
	assert_str(line).not_contains(ContractLinkChecks.KEPT_SKILLS_FIELD)


## A body that walked back up and ended its run alive (D-RETURN, RFC 0008 B3):
## the payload `RunBottom` builds, shaped like `42_returned.json`.
func test_a_valid_return_is_accepted_and_announced() -> void:
	var announced: Array = []
	var record := func(payload: Dictionary) -> void: announced.append(payload)
	EventSink.returned_submitted.connect(record)

	var payload := {"actor": "player:1", "deepest_floor": 10}
	assert_bool(EventSink.submit_returned(payload)).is_true()

	EventSink.returned_submitted.disconnect(record)
	assert_array(announced).is_equal([payload])
	(
		assert_array(EventSink.events())
		. override_failure_message("a return is a single fact, not a window the motif ring replays")
		. is_empty()
	)


func test_an_off_contract_return_is_rejected_and_never_announced() -> void:
	var announced: Array = []
	var record := func(payload: Dictionary) -> void: announced.append(payload)
	EventSink.returned_submitted.connect(record)

	assert_bool(EventSink.submit_returned({"actor": "player:1", "deepest_floor": -1})).is_false()
	assert_bool(EventSink.submit_returned({"actor": "", "deepest_floor": 10})).is_false()
	assert_bool(EventSink.submit_returned({"actor": "player:1"})).is_false()

	EventSink.returned_submitted.disconnect(record)
	assert_array(announced).is_empty()
