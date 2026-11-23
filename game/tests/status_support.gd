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
	suite: GdUnitTestSuite, arena: Arena, player: PlayerActor, gap := 40.0
) -> BattleActionMenu:
	var fight := TestSupport.make_combat_arena(arena, player, gap)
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
	suite: GdUnitTestSuite,
	player: PlayerActor,
	viewport: Vector2,
	phone := true,
	states := "six",
	skills := 3
) -> TouchControls:
	LedgerSupport.grant_many(suite, player.actor_id, skills)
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
	if (
		controls.row_pager.visible()
		and (
			TouchBottomRow
			. pager_rect(controls.size, controls.safe_insets(), controls.safe_bottom_margin())
			. intersects(rect)
		)
	):
		hits.append("pager")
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


## The fight the way a touch build runs it: the docked bar hidden, as `_attach_touch_controls` does.
## A coroutine: `await` it.
static func touch_fight(
	suite: GdUnitTestSuite, arena: Arena, player: PlayerActor, gap := 40.0
) -> BattleActionMenu:
	var menu := enter_fight(suite, arena, player, gap)
	menu.touch_controls_active = true
	menu._process(0.0)
	var panel := player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel
	quiet(player, panel)
	await settle(suite)
	quiet(player, panel)
	return menu


## The pad and every visible action circle as `{name, center, radius}`.
static func all_circles(controls: TouchControls) -> Array[Dictionary]:
	var out: Array[Dictionary] = [
		{
			"name": "pad",
			"center": controls.stick_center(),
			"radius": TouchLayout.pad_radius(controls)
		}
	]
	for action: String in controls.visible_button_actions():
		out.append(
			{
				"name": action,
				"center": controls.button_center(action),
				"radius": TouchLayout.button_radius(controls)
			}
		)
	return out


## Every control circle stays on the screen, at least 44 px across, and touches no other circle.
static func assert_circles_fit(
	suite: GdUnitTestSuite, controls: TouchControls, label: String, viewport: Vector2
) -> void:
	var circles := all_circles(controls)
	var screen := Rect2(Vector2.ZERO, viewport)
	for first: int in circles.size():
		var disc: Dictionary = circles[first]
		var centre: Vector2 = disc["center"]
		var radius: float = disc["radius"]
		var box := Rect2(centre - Vector2(radius, radius), Vector2(radius, radius) * 2.0)
		(
			suite
			. assert_bool(screen.encloses(box))
			. override_failure_message("%s: %s leaves the viewport %s" % [label, disc["name"], box])
			. is_true()
		)
		(
			suite
			. assert_float(radius * 2.0)
			. override_failure_message("%s: %s under the touch minimum" % [label, disc["name"]])
			. is_greater_equal(UITokens.BUTTON_HEIGHT_TOUCH - 0.001)
		)
		for second: int in range(first + 1, circles.size()):
			var other: Dictionary = circles[second]
			(
				suite
				. assert_float(centre.distance_to(other["center"]))
				. override_failure_message(
					"%s: %s overlaps %s" % [label, disc["name"], other["name"]]
				)
				. is_greater(radius + float(other["radius"]))
			)


## The screen rect a hostile `offset_tiles` tiles from the player covers at the worst-case world
## zoom: the player draws at the screen centre, and `enemy`'s own half extent sets the size.
static func hostile_square(
	controls: TouchControls, offset_tiles: Vector2, enemy: GuardedBody
) -> Rect2:
	var zoom := PlayerCameraRig.CAMERA_ZOOM_MULTIPLIER * PlayerCameraRig.CAMERA_MAX_ZOOM
	var half := Vector2.ONE * enemy.half_extent() * zoom
	var centre := controls.size * 0.5 + offset_tiles * Arena.TILE_PX * zoom
	return Rect2(centre - half, half * 2.0)


## Downs `player` with a keep row shown: `held` slots on a started run, the body's ledger as the
## row's options.
static func down_with_keep(
	suite: GdUnitTestSuite, arena: Arena, player: PlayerActor, held := 2
) -> void:
	arena.run_state.start_run(20261007)
	RunSlots.store(
		arena.run_state.body_slots,
		player.actor_id,
		{RunSlots.HELD_KEY: held, RunSlots.UNLOCKED_KEY: false, RunSlots.NEXT_PRICE_KEY: 0.0}
	)
	TestSupport.down_player(suite, player, TestSupport.ROOMY_CEILING)


## Every circle of the keep group's current page is a slot of the one bottom row (#1197): at
## `TouchLayout.button_center(slot)`, with the action circles' radius, its top on the row's circle
## top and clear of the status band, reachable by `TouchKeepLayout.entry_at` and the tap node, and
## clear of the action pager target and the stick zone.
static func assert_keep_page_in_row(
	suite: GdUnitTestSuite, controls: TouchControls, label: String
) -> void:
	var size := controls.size
	var insets := controls.safe_insets()
	var bm := controls.safe_bottom_margin()
	var keep_insets := TouchKeepLayout.with_bottom_margin(insets, bm)
	var s := TouchLayout.scale_of(controls)
	var radius := TouchControls.BUTTON_RADIUS_PX * s
	var circle_top := TouchBottomRow.circle_top_y(size, insets, bm)
	var band_end := TouchTopRow.band_rect(size, insets).end.y
	var entries := controls.downed_keep_actions()
	var action_pager := TouchBottomRow.pager_rect(size, insets, bm)
	var stick := controls.stick_center()
	(
		suite
		. assert_float(TouchKeepLayout.circle_radius(size, keep_insets))
		. override_failure_message(label + " keep radius")
		. is_equal_approx(radius, 0.001)
	)
	for index: int in entries.size():
		var at := controls.downed_keep_button_center(entries[index])
		var where := "%s circle %d at %s" % [label, index, at]
		(
			suite
			. assert_vector(at)
			. override_failure_message(where + " is not row slot %d" % index)
			. is_equal_approx(
				TouchLayout.button_center(index, size, insets, bm), Vector2.ONE * 0.001
			)
		)
		(
			suite
			. assert_float(at.y - radius)
			. override_failure_message(where + " top above the row's circle top")
			. is_greater_equal(circle_top - 0.001)
		)
		(
			suite
			. assert_float(at.y - radius)
			. override_failure_message(where + " under the band")
			. is_greater(band_end)
		)
		(
			suite
			. assert_dict(TouchKeepLayout.entry_at(at, entries, size, keep_insets))
			. override_failure_message(where + " is not hit by entry_at")
			. is_equal(entries[index])
		)
		(
			suite
			. assert_bool(TouchStatusTap.claimed(controls, at))
			. override_failure_message(where + " not claimed")
			. is_true()
		)
		(
			suite
			. assert_bool(circle_misses_rect(at, radius, action_pager))
			. override_failure_message(where + " meets the action pager")
			. is_true()
		)
		(
			suite
			. assert_float(at.distance_to(stick))
			. override_failure_message(where + " in the stick zone")
			. is_greater_equal(TouchControls.STICK_RADIUS_PX * s + radius - 0.001)
		)


## Every page of `controls`' one bottom row, page 0 first, left where it started: the actions,
## the keep entries and the payer entries each page shows, in order, and each page's kind.
static func row_pages(controls: TouchControls) -> Dictionary:
	var actions: Array[String] = []
	var keep: Array[Dictionary] = []
	var payers: Array[Dictionary] = []
	var kinds: Array[String] = []
	var pager := controls.row_pager
	pager.reset()
	controls.visible_button_actions()
	var sources := controls._downed_source_actions()
	for _page: int in pager.count():
		actions.append_array(controls.visible_button_actions())
		keep.append_array(controls.downed_keep_actions())
		for index: int in sources.size():
			if pager.slot(TouchPager.KIND_PAYER, index) >= 0:
				payers.append(sources[index])
		kinds.append(String(pager.current().get("kind", "")))
		pager.go(1)
	pager.reset()
	controls.visible_button_actions()
	return {"actions": actions, "keep": keep, "payers": payers, "kinds": kinds}


## A tap: a touch press then its release at `at`, through `suite`'s viewport.
static func tap(suite: Node, index: int, at: Vector2) -> void:
	send_touch(suite, index, at, true)
	send_touch(suite, index, at, false)
