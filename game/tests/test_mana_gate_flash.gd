extends GdUnitTestSuite

# The mana-gate flash from P2 (#56), split out of `test_hit_feedback.gd`
# when P4 (#58) landed beside it and the shared suite crossed gdlint's
# public-method ceiling. Same setup as that suite: a player and a quiet enemy,
# every case driving `VerbController.resolve()` and reading the visual back.

## The four social verbs, each refused in turn. The flash no longer keys on the
## verb (RFC 0018 H4): it takes the hue of whichever pool was short.
const _SOCIAL_VERBS := ["persuade", "intimidate", "deceive", "soothe"]
## R7's silent half: every verb that mana-gates but is not social. `parry` is
## absent because `resolve_parry()` never reaches `_gate_fail_reason()`, so it is
## silent by construction rather than by a case this table could drive.
const _NON_SOCIAL_GATED_VERBS := ["dodge", "strike", "jump", "sprint"]
## The ceiling on `_tick_past_last_press`'s spin, so a stopped clock fails the
## case it is in rather than hanging the run. Generous by design — it is a bound,
## not an expectation.
const _MAX_CLOCK_POLL_FRAMES := 600

var _player: PlayerActor
var _enemy: EnemySquare
var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	HitStop.reset()
	DamageNumbers.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_enemy = _spawn_quiet_enemy("enemy:test", Vector2(40.0, 0.0))


func after_test() -> void:
	if _net != null:
		_net.teardown()
		_net = null
	EventSink.clear()
	HitStop.reset()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## The refusal a player is most likely to misread as a dropped input: a social
## verb pressed on an empty pool does nothing visible at all today. The bar that
## refused it flashes, in the hue of the pool that was short (RFC 0018 H4), so
## the answer to "why did nothing happen" is on the bar that has it.
##
## A settle between the press and the read: `resolve()` only stamps the
## breadcrumb, and `HitFeedbackComponent._process` is what turns it into a
## flash — see `_tick_past_last_press` for why the presses are also spaced on
## the clock rather than only on frames.
func test_a_body_short_social_refusal_flashes_the_body_hue() -> void:
	for verb: String in _SOCIAL_VERBS:
		_starve_player()
		await _tick_past_last_press()
		var event: Dictionary = _player.verb_controller.resolve(verb, {"target": _enemy})
		await _settle()
		(
			assert_str(event["outcome"])
			. override_failure_message("%s on an empty pool has to be refused" % verb)
			. is_equal("fail")
		)
		var component := _player.hit_feedback_component
		(
			assert_bool(component.is_mana_bar_flashing())
			. override_failure_message("a refused %s owes the player a reason on the bar" % verb)
			. is_true()
		)
		assert_str(component.mana_bar_flash_pool()).is_equal("body")
		TestSupport.assert_color(
			self,
			component.mana_bar_flash_color(),
			UITokens.POOL_BODY,
			"a body-short refused %s flashes in the body hue" % verb
		)
		assert_bool(component.is_pool_flashing("body")).is_true()
		assert_bool(component.is_pool_flashing("mana")).is_false()


## The mana-short half: an infused social verb whose body cost is payable but
## whose infusion mana is not rolls against mana, so the flash is the mana hue.
func test_a_mana_short_infused_refusal_flashes_the_mana_hue() -> void:
	TestSupport.grant_to(_player, [TestSupport.make_shape_effect()])
	for verb: String in _SOCIAL_VERBS:
		_player.cooldowns.clear()
		_player.hit_feedback_component._mana_flash_until_ms = Time.get_ticks_msec() - 1
		TestSupport.force_red_failure(_player)
		TestSupport.set_pools(_player, 150.0, 0.0)
		await _tick_past_last_press()
		var event: Dictionary = _player.verb_controller.resolve(
			verb, {"target": _enemy, "infusion": "heat"}
		)
		await _settle()
		(
			assert_str(event["outcome"])
			. override_failure_message("infused %s on an empty mana pool has to be refused" % verb)
			. is_equal("fail")
		)
		var component := _player.hit_feedback_component
		assert_str(component.mana_bar_flash_pool()).is_equal("mana")
		TestSupport.assert_color(
			self,
			component.mana_bar_flash_color(),
			UITokens.POOL_MANA,
			"a mana-short refused %s flashes in the mana hue" % verb
		)
		assert_bool(component.is_pool_flashing("mana")).is_true()
		assert_bool(component.is_pool_flashing("body")).is_false()


## R7: the flash is the social channel's, and only the social channel's. A
## dodge or a strike refused on an empty pool already reads as a body that did
## not move; adding a bar flash to it would make the one channel that needs the
## explanation indistinguishable from the four that do not.
func test_a_mana_gated_dodge_strike_jump_sprint_never_flashes_the_mana_bar() -> void:
	for verb: String in _NON_SOCIAL_GATED_VERBS:
		_starve_player()
		await _tick_past_last_press()
		var event: Dictionary = _player.verb_controller.resolve(verb, {"target": _enemy})
		await _settle()
		(
			assert_str(event["outcome"])
			. override_failure_message("%s on an empty pool has to be refused" % verb)
			. is_equal("fail")
		)
		(
			assert_bool(_player.hit_feedback_component.is_mana_bar_flashing())
			. override_failure_message(
				"%s is not a social verb, so its refusal stays silent" % verb
			)
			. is_false()
		)


## The plumbing half of the flash, mirroring
## `test_will_bar_tints_by_disposition_band`'s structure: the component owns the
## deadline, and `Actor._style_bars()`/`_update_bars()` is what turns it into a
## colour on screen. The fill is already the pool hue, so the flash lights the
## bar's track instead, and only the short pool's bar answers.
func test_actor_style_bars_flashes_the_short_pools_track_not_the_fill() -> void:
	await get_tree().process_frame
	var base_track := TestSupport.track_color(_player, "ManaBar")

	_player.hit_feedback_component.flash_mana_bar("body")
	await get_tree().process_frame
	TestSupport.assert_color(
		self,
		TestSupport.track_color(_player, "ManaBar"),
		base_track,
		"a body-short flash leaves the mana bar's track alone"
	)

	_player.hit_feedback_component.flash_mana_bar("mana")
	await get_tree().process_frame
	TestSupport.assert_color(
		self,
		TestSupport.track_color(_player, "ManaBar"),
		UITokens.POOL_MANA,
		"a mana-short flash lights the mana bar's track in the mana hue"
	)
	TestSupport.assert_color(
		self,
		TestSupport.fill_color(_player, "ManaBar"),
		UITokens.POOL_MANA,
		"the fill stays the pool hue throughout"
	)

	# Back-dated rather than waited out, the same idiom the hit-stop case uses:
	# what is under test is "now >= deadline", not 100ms.
	_player.hit_feedback_component._mana_flash_until_ms = Time.get_ticks_msec() - 1
	await get_tree().process_frame

	TestSupport.assert_color(
		self,
		TestSupport.track_color(_player, "ManaBar"),
		base_track,
		"the track has to go back to its own colour once the flash deadline passes"
	)
	TestSupport.assert_color(
		self,
		TestSupport.fill_color(_player, "ManaBar"),
		UITokens.POOL_MANA,
		"the fill is the pool hue after the flash too"
	)


## RFC 0018 S2: the mana bar's base fill is the `POOL_MANA` token, not whatever
## the project theme's `ProgressBar` fill happens to be.
func test_mana_bar_base_fill_is_the_pool_mana_token() -> void:
	var player: PlayerActor = auto_free(TestSupport.make_player("player:mana"))
	add_child(player)
	player._process(0.0)

	TestSupport.assert_color(
		self,
		TestSupport.fill_color(player, "ManaBar"),
		UITokens.POOL_MANA,
		"the mana bar draws the pool's own hue"
	)


## The delivery half, and the reason the flash is armed off a replicated
## breadcrumb rather than at the resolution site: `resolve()` runs on the
## multiplayer authority and nowhere else, so a flash armed by a direct call
## there is a flash only the authority's own process ever draws. Every case above
## drives a listen-server player, where those two processes happen to be the same
## one — this is the case where they are not.
func test_a_non_authority_peer_sees_the_mana_gate_flash_the_authority_armed() -> void:
	_net = NetLoopback.new(get_tree())
	var client_actor := await _net.spawn_client_owned_player()
	(
		assert_object(client_actor)
		. override_failure_message("NetLoopback failed to spawn a client-owned player")
		. is_not_null()
	)
	var server_actor: Actor = _net.server_arena.actor_for_peer(client_actor.owner_peer_id)
	var target := TestSupport.add_enemy_to_arena(
		_net.server_arena, "enemy:refuser", server_actor.global_position + Vector2(40.0, 0.0)
	)
	auto_free(target)
	target.set_physics_process(false)

	server_actor.cooldowns.clear()
	TestSupport.force_red_failure(server_actor)
	var event: Dictionary = server_actor.verb_controller.resolve("persuade", {"target": target})
	(
		assert_str(event["outcome"])
		. override_failure_message("persuade on an empty pool has to be refused on the server")
		. is_equal("fail")
	)

	# Pumped until the flash itself is up rather than until the breadcrumb lands
	# and then waiting a fixed number of frames after it: the window is only
	# 100ms, so a fixed wait would be racing the deadline under test.
	await _net.pump_until(
		func() -> bool: return client_actor.hit_feedback_component.is_mana_bar_flashing()
	)

	(
		assert_bool(client_actor.hit_feedback_component.is_mana_bar_flashing())
		. override_failure_message(
			"the remote peer's own bar never flashed for the refusal it observed"
		)
		. is_true()
	)
	assert_str(client_actor.hit_feedback_component.mana_bar_flash_pool()).is_equal("body")
	TestSupport.assert_color(
		self,
		client_actor.hit_feedback_component.mana_bar_flash_color(),
		UITokens.POOL_BODY,
		"a remote peer's flash carries the short pool's hue, not a default"
	)


## Three frames, the same wait `test_hit_feedback.gd` uses: the component diffs
## the breadcrumb in its own `_process`, which runs after the controller stamped
## it.
func _settle() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame


## The breadcrumb is a millisecond stamp, and a headless frame is far shorter
## than a millisecond — so two presses a frame apart carry the same stamp and the
## second one is not a change any peer can see. Waited out against the clock
## itself rather than a fixed sleep: a sleep long enough for a loaded full-suite
## run is a number nothing here can justify, and one that is too short fails only
## under load.
func _tick_past_last_press() -> void:
	var mark := _player.last_mana_gate_fail_at_ms
	for _frame in _MAX_CLOCK_POLL_FRAMES:
		if Time.get_ticks_msec() > mark:
			return
		await get_tree().process_frame


## An empty pool and a clear cooldown table: what these cases refuse on has to be
## the mana gate specifically, not a cooldown left behind by the previous
## verb in the table. The flash is back-dated out of the way for the same reason
## — the previous verb's 100ms window outlives the frames these loops step, so
## without this an iteration could pass on the flash before it rather than its
## own.
func _starve_player() -> void:
	_player.cooldowns.clear()
	_player.hit_feedback_component._mana_flash_until_ms = Time.get_ticks_msec() - 1
	# Since B4 an empty pool buys a roll rather than a refusal, and the flash arms
	# off a roll that *missed* — so "starved" has to mean a roll that cannot land.
	TestSupport.force_red_failure(_player)


## Every case here awaits real frames, and an enemy left to its own devices will
## spend them attacking — which lands verbs this suite never asked for and adds
## flashes and numbers to the ones it is counting. `_physics_process` is the
## only thing driving `EnemySquare.tick()`, so switching it off leaves the body
## fully intact as a target while making the frames deterministic.
func _spawn_quiet_enemy(actor_id: String, offset: Vector2) -> EnemySquare:
	var enemy := auto_free(TestSupport.make_enemy(actor_id)) as EnemySquare
	add_child(enemy)
	enemy.set_physics_process(false)
	enemy.global_position = _player.global_position + offset
	return enemy
