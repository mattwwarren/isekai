class_name StatusSupport
extends RefCounted

## Shared fixtures for the status strip's three UI suites (RFC 0018 H2, #1085):
## `test_status_strip.gd`, `test_status_touch.gd` and `test_status_list.gd`, and
## `test_pool_panel.gd`'s settle. Not a suite: it sits on the non-suite exclusion
## list in `scripts/game-tests.sh`. Static, taking the calling suite wherever it
## asserts or frees, as `LedgerSupport` and `NetLoopback` do.

const DESKTOP := Vector2(1152.0, 648.0)
const WIDE := Vector2(2640.0, 1080.0)
const PHONE := Vector2(844.0, 390.0)
const SMALL := Vector2(640.0, 360.0)


## Three frames: container layout and the panel's per-frame room are deferred, so a case
## that measures a rect settles first.
static func settle(suite: Node) -> void:
	await suite.get_tree().process_frame
	await suite.get_tree().process_frame
	await suite.get_tree().process_frame


## Ten live states: a break, a backlash, four exhaustion checkpoints, a heat rider, a
## streak, a running HP regen and a scar.
static func many_states(suite: GdUnitTestSuite, player: PlayerActor) -> void:
	var arena := Arena.containing(player)
	player.last_social_verb = VerbParams.INTIMIDATE
	player.enter_break_state(SocialParams.BETRAY_STATE, TimelineClock.BASE_INTERVAL_TICKS * 3)
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	BacklashRemap.apply(
		player,
		{
			"id": "backlash:sub",
			"op": "verb_substitute",
			"from": "intimidate",
			"to": "persuade",
			"duration_turns": 3
		},
		rng
	)
	player.exhaustion_component.current = 85.0
	StatModifiers.set_timed(player, "rider:heat", 0, "attr.con", -3.0, 3)
	var enemy := MomentumSupport.opponent_beside(suite, arena, player)
	MomentumSupport.press(player, VerbParams.STRIKE, {"target": enemy})
	EffectSupport.apply_effects(player, "skill:regen", [EffectSupport.regen("hp", 5.0, 3)])
	arena.run_state.scars = 1


## Six live states: four exhaustion checkpoints (exhaustion at 85), a heat rider and a scar.
static func six_states(player: PlayerActor) -> void:
	player.exhaustion_component.current = 85.0
	StatModifiers.set_timed(player, "rider:heat", 0, "attr.con", -3.0, 3)
	Arena.containing(player).run_state.scars = 1


## Starts a fight beside `player` and returns the docked battle bar, run once so it shows.
static func enter_fight(
	suite: GdUnitTestSuite, arena: Arena, player: PlayerActor
) -> BattleActionMenu:
	var fight := TestSupport.make_combat_arena(arena, player)
	suite.auto_free(fight["enemy"])
	arena.turn_controller.enabled = true
	arena.turn_controller.begin_battle(player)
	var menu := player.screens.battle_action_menu()
	suite.assert_object(menu).is_not_null()
	menu._process(0.0)
	return menu


## A `TouchControlsLayer`/`TouchControls` pair on `player`, sized to `viewport`, with the
## panel fitted to it and the tap node attached the way `PlayerLocalSurfaces` does.
## `phone` switches the headless geometry to the phone's (the 84 px gesture guard).
static func touch_rig(
	player: PlayerActor, panel: PoolPanel, viewport: Vector2, phone := false
) -> TouchControls:
	var layer := CanvasLayer.new()
	layer.name = "TouchControlsLayer"
	var controls := TouchControls.new()
	controls.name = "TouchControls"
	controls.player = player
	layer.add_child(controls)
	player.add_child(layer)
	controls._touch_surface_enabled = phone
	controls.size = viewport
	TouchStatusTap.attach(player, panel.status_strip())
	panel._fit_to(viewport)
	return controls


## Pushes a touch press or release through `suite`'s viewport, the path real input takes.
static func send_touch(suite: Node, index: int, at: Vector2, pressed: bool) -> void:
	var event := InputEventScreenTouch.new()
	event.index = index
	event.position = at
	event.pressed = pressed
	suite.get_viewport().push_input(event)


## Pushes a touch drag of `index` to `at`, `relative` from the last position.
static func send_drag(suite: Node, index: int, at: Vector2, relative := Vector2.ZERO) -> void:
	var event := InputEventScreenDrag.new()
	event.index = index
	event.position = at
	event.relative = relative
	suite.get_viewport().push_input(event)
