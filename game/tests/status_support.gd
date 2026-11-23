class_name StatusSupport
extends RefCounted

## Shared fixtures for the status strip's three UI suites (RFC 0018 H2, #1085):
## `test_status_strip.gd`, `test_status_touch.gd` and `test_status_list.gd`, and
## `test_pool_panel.gd`'s settle. Not a suite: it sits on the non-suite exclusion
## list in `scripts/game-tests.sh`. Static, taking the calling suite wherever it
## asserts or frees, as `LedgerSupport` and `NetLoopback` do. It also holds the battle bar's
## width helpers (`row_natural_width`, `assert_infused_line`) for the bar's suites (#1169).

const DESKTOP := Vector2(1152.0, 648.0)
const WIDE := Vector2(2640.0, 1080.0)
const PHONE := Vector2(844.0, 390.0)
const SMALL := Vector2(640.0, 360.0)
## Under the top-row floor (usable 560 < 576): the legacy column cluster stays full size here.
const NARROW := Vector2(560.0, 360.0)
## Tall enough that a touch rig's pad (its top 300 px above the bottom) leaves the strip its
## full form (R2′): 1152 wide at scale 1.0, and 2640 wide at scale 2.0.
const TALL := Vector2(1152.0, 960.0)
const TALL_WIDE := Vector2(2640.0, 1600.0)
## How far a rect may reach into a control circle's edge and still count as clear of it: a
## list that ends exactly at the pad's top touches it at one point and draws over nothing.
const TANGENT_PX := 0.5


## Points `component`'s host-log sink (#1171) at a fresh array and returns it, so a suite
## reads back what the real mutators logged. Here rather than in `TestSupport`, beside
## `make_exhaustion_component`, only because that file sits at gdlint's `max-file-lines`.
static func exhaustion_log_into(component: ExhaustionComponent) -> Array[String]:
	var lines: Array[String] = []
	component.log_sink = func(line: String) -> void: lines.append(line)
	return lines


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


## Grants `player`'s actor one damage type's shape effect, for an infused button. No assertion.
static func grant_damage_type(actor: Actor, damage_type: String) -> bool:
	return TestSupport.grant_to(
		actor,
		[TestSupport.make_shape_effect({"damage_type": damage_type})],
		"skill:%s" % damage_type
	)


## The width a row needs on one line: its visible children's minimum widths with the bar's
## button gap between them. A flow has no meaningful minimum of its own, so this replaces
## `row.get_combined_minimum_size().x` where a row wraps. No assertion.
static func row_natural_width(row: Container) -> float:
	var widths: Array = []
	for child: Node in row.get_children():
		var control := child as Control
		if control != null and control.visible:
			widths.append(control.get_combined_minimum_size().x)
	return BattleBarLayout.natural_width(widths, UITokens.SPACE_2)


## The infused buttons fit a 1024 px bar at four to the line and not five (824 fits 960, 1032
## does not). Fits `menu` at 1024x768 and settles it first. Each infused button is no wider than
## its own width token; the infused flow fits the panel's content width.
static func assert_infused_line(suite: GdUnitTestSuite, menu: BattleActionMenu) -> void:
	menu._fit_to(Vector2(1024.0, 768.0))
	menu._process(0.0)
	var avail := menu._panel.size.x - 2.0 * UITokens.SPACE_3
	var per_line := BattleInfusionButtons.PER_LINE
	var button_w := BattleInfusionButtons.BUTTON_WIDTH_PX
	for key: String in menu._buttons:
		if not key.contains("+"):
			continue
		var button := menu._buttons[key] as Button
		suite.assert_float(button.get_combined_minimum_size().x).is_less_equal(button_w)
	suite.assert_float(per_line * button_w + (per_line - 1) * UITokens.SPACE_2).is_less_equal(avail)
	suite.assert_float((per_line + 1) * button_w + per_line * UITokens.SPACE_2).is_greater(avail)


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


## Refreshes `player`'s strip, past the callout's time, and hands `panel`'s room to it, so the
## rows (not the callout) are what is measured.
static func quiet(player: PlayerActor, panel: PoolPanel) -> void:
	panel.status_strip().refresh(player, 1000)
	panel._apply_room()
	panel.status_strip().refresh(player, 1000 + UITokens.CALLOUT_MS + 1)
	panel._apply_room()


## The touch rig at `viewport` with three granted skills (H3's row in the stack) and, for
## `states == "six"`, six live states, settled and quiet. A coroutine: `await` it. `phone`
## is `touch_rig`'s (the 84 px gesture guard).
static func phone_rig(
	suite: GdUnitTestSuite, player: PlayerActor, viewport: Vector2, phone := true, states := "six"
) -> TouchControls:
	LedgerSupport.grant_many(suite, player.actor_id, 3)
	var panel := player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel
	var controls := touch_rig(player, panel, viewport, phone)
	quiet(player, panel)
	if states == "six":
		six_states(player)
	quiet(player, panel)
	await settle(suite)
	quiet(player, panel)
	return controls


### `control`'s rect in viewport pixels with every ancestor's scale applied. `get_global_rect()`
## ignores a parent's scale, and the pool panel is scaled (the idiom of `StatusStrip.entry_rect`).
static func scaled_rect(control: Control) -> Rect2:
	return Rect2(control.global_position, control.size * control.get_global_transform().get_scale())


## The pool rows' rect in viewport pixels: the panel's position and width, and the live pool
## block (a red line grows it) at the panel's scale. Excludes the skill row and the strip.
static func pool_rows_rect(panel: PoolPanel) -> Rect2:
	return Rect2(
		panel.position,
		Vector2(panel.panel_rect().size.x, panel.pool_block_height() * panel.scale.x)
	)


## Each pool's number label as drawn, in viewport pixels.
static func number_label_rects(panel: PoolPanel) -> Array[Rect2]:
	var rects: Array[Rect2] = []
	for id: StringName in PoolReadout.POOLS:
		rects.append(scaled_rect(panel._rows[id]["number"] as Control))
	return rects


## True when the circle at `centre` with `radius` does not touch `rect`.
static func circle_misses_rect(centre: Vector2, radius: float, rect: Rect2) -> bool:
	var nearest := Vector2(
		clampf(centre.x, rect.position.x, rect.end.x), clampf(centre.y, rect.position.y, rect.end.y)
	)
	return nearest.distance_to(centre) > radius


## The names ("pad", or a button's action) of every touch control circle that meets `rect`,
## each tested as the circle it is drawn as. Reads `TouchControls` directly, not
## `TouchCluster`, so the check does not depend on the code under test. A rect that only
## touches a circle's edge (within `TANGENT_PX`) does not meet it: nothing is drawn over.
static func discs_touching(controls: TouchControls, rect: Rect2) -> Array[String]:
	var hits: Array[String] = []
	if not circle_misses_rect(
		controls.stick_center(), TouchLayout.pad_radius(controls) - TANGENT_PX, rect
	):
		hits.append("pad")
	for action: String in controls.visible_button_actions():
		var centre := controls.button_center(action)
		if not circle_misses_rect(centre, TouchLayout.button_radius(controls) - TANGENT_PX, rect):
			hits.append(action)
	return hits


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


## The phone top row's rect in viewport pixels, read off the panel's own node (#1192), not from
## `TouchTopRow`, so a test of the geometry does not read back from the code under test.
static func top_row_rect(panel: PoolPanel) -> Rect2:
	return scaled_rect(panel.get_node("TopRow") as Control)


## Each skill chip's rect in viewport pixels in the compact form: every visible line of the row.
static func skill_chip_rects(panel: PoolPanel) -> Array[Rect2]:
	var rects: Array[Rect2] = []
	for cell: Dictionary in panel.skill_row()._cells:
		var line := cell["line"] as Control
		if line.visible:
			rects.append(scaled_rect(line))
	return rects
