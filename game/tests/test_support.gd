class_name TestSupport
extends RefCounted

## Shared construction for the B1 suites. Not a test suite itself — gdUnit4
## only collects `GdUnitTestSuite` subclasses. The stub oracle link and its
## frame builders live in `LinkSupport`, the floor-document fixtures in
## `FloorFixtures`, and the whole-tree source sweeps' walk in `SourceSweep`.

const PLAYER_SCENE := "res://scenes/player_actor.tscn"
const ENEMY_SCENE := "res://scenes/enemy_square.tscn"
const NPC_SCENE := "res://scenes/npc_square.tscn"
const ARENA_SCENE := "res://scenes/arena.tscn"
## Eight tiles down the arena's long axis — far enough that an opening is an
## approach rather than an ambush, close enough to stay on screen. Lived on
## `GameBootstrap` until B3 gave floor 0 its own `spawns`; the three suites that
## measure from it (layout bounds, spawn-order regression, approach budget) need
## the calibration value, not the bootstrap wiring that used to carry it.
const ENEMY_START_OFFSET := Vector2(256.0, 0.0)
## `FloorSpawner.spawn_actor_id`'s id for the one hostile
## `FloorFixtures.make_hostile_spawn("room:1", 0, 1, ...)` puts in `room:1`'s first
## entry and first index -- the fixture `FloorFixtures.make_two_room_floor_doc`
## (`test_meditation.gd`, `test_neutral_ground.gd`,
## `test_downed_ratchet.gd`) and `test_floor_respawn.gd` build with that exact call.
## Hoisted here once the three had each redefined it identically, so a mint-side
## format change is one constant to fix rather than three fixtures to notice
## have gone stale.
const ROOM_ONE_HOSTILE_ID := "enemy:room:1:0:0"
## Ceiling far past any option's cost or fixture's `hp_max`, so a single downing is
## always the emptying blow: it never falls through to the ordinary death, and a
## case's many spends never exhaust it. Hoisted once the eight suites that wanted it
## had each redefined it identically.
const ROOMY_CEILING := 1000.0
## `settle_engine_clock`'s bar: a frame whose delta is within this of its wall
## length is in step. A steady headless frame drifts by ~1.4ms under the
## engine's own jitter smoothing, so the bar sits just above that.
const CLOCK_SETTLE_TOLERANCE_MS := 2.0
## Consecutive in-step frames before the clock counts as settled: one can be a
## bank paid down to nearly nothing, two in a row is the steady state.
const CLOCK_SETTLE_FRAMES_IN_STEP := 2
## A banked stall is paid out within two or three frames; sixty is most of a
## second of headless frames, far past any bank seen under the full suite.
const CLOCK_SETTLE_MAX_FRAMES := 60
## The stub link's address: never dialled, the suite's peer factory is stubbed.
const ORACLE_URL := "http://oracle.invalid:8000"
## The world id a stub link is configured with.
const ORACLE_WORLD := "world-1"
## One 60Hz frame, the step `OracleLink.poll` is driven with in the link helpers.
const LINK_TICK := 1.0 / 60.0
## How close a replicated or reverted position must land to count as arrived.
const POSITION_EPSILON := 0.5
## Base `verb_params.dodge` columns, restated so a failure reads as "the fold
## (or the layer) moved it" rather than as a mystery number. Asserted against the
## resource in `test_effect_interpreter.gd`'s
## `test_the_base_dodge_columns_are_what_these_tests_assume`.
const BASE_DODGE_COST := 22.0
const BASE_DODGE_RANGE := 140.0
const BASE_DODGE_COOLDOWN_TURNS := 1

## Bumped once per `add_hostile_group` call so every call mints fresh ids.
static var _hostile_group_ordinal := 0


static func make_player(actor_id: String = "player:test") -> PlayerActor:
	var player: PlayerActor = load(PLAYER_SCENE).instantiate()
	player.actor_id = actor_id
	return player


static func make_enemy(actor_id: String = "enemy:test") -> EnemySquare:
	var enemy: EnemySquare = load(ENEMY_SCENE).instantiate()
	enemy.actor_id = actor_id
	enemy.disposition = -1.0
	return enemy


static func make_arena() -> Arena:
	return load(ARENA_SCENE).instantiate()


static func join(net: NetLoopback) -> Array:
	var port := await net.connect_peers()
	if port <= 0:
		return [null, null]
	var peer_id := net.client_api.get_unique_id()
	net.server_arena.floor_spawner.spawn_player(peer_id)
	await net.pump_until(func() -> bool: return net.client_arena.actor_for_peer(peer_id) != null)
	return [net.server_arena.actor_for_peer(peer_id), net.client_arena.actor_for_peer(peer_id)]


static func strike_events() -> Array:
	return EventSink.events().filter(
		func(event: Dictionary) -> bool:
			return event.get(ContractVocabulary.EVENT_VERB_FIELD) == VerbParams.STRIKE
	)


## Spawns an enemy into `arena` at `at`. `auto_free()` lives on `GdUnitTestSuite`,
## which this class deliberately does not extend (see `NetLoopback`), so the
## caller wraps the return value in `auto_free()`.
static func add_enemy_to_arena(arena: Arena, actor_id: String, at: Vector2) -> EnemySquare:
	var enemy: EnemySquare = make_enemy(actor_id)
	arena.actors.add_child(enemy, true)
	enemy.global_position = at
	return enemy


## A fight stood up in `arena`, which the caller has already put in the tree:
## `player` (else a fresh `make_player()` at the origin) and one hostile `gap` px
## along +x with physics off, so the player is in combat (D-MANA) and nothing
## walks. Returns {"player", "enemy"}; the caller wraps each in `auto_free()`,
## as with `add_enemy_to_arena`.
static func make_combat_arena(arena: Arena, player: Actor = null, gap := 40.0) -> Dictionary:
	if player == null:
		player = make_player()
		arena.actors.add_child(player, true)
		player.global_position = Vector2.ZERO
	var at := player.global_position + Vector2(gap, 0.0)
	var enemy := add_enemy_to_arena(arena, "enemy:near", at)
	enemy.set_physics_process(false)
	return {"player": player, "enemy": enemy}


## A body that never moves, on the actor layer at `at`: the stand-in for a
## persona NPC planted in the bot's way (#459). A 24x24 box, a body's size, that
## collides with nothing itself. Added to `arena` rather than `arena.actors`,
## because loops over `arena.actors` expect every child there to be an `Actor`.
## The caller wraps the return value in `auto_free()`, as with
## `add_enemy_to_arena`.
static func add_static_blocker(arena: Arena, at: Vector2) -> CharacterBody2D:
	var blocker := CharacterBody2D.new()
	blocker.name = "StaticBlocker"
	blocker.collision_layer = PhysicsLayers.ACTOR
	blocker.collision_mask = 0
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2(24.0, 24.0)
	shape.shape = box
	blocker.add_child(shape)
	arena.add_child(blocker, true)
	blocker.global_position = at
	return blocker


## `count` hostiles of one archetype and speed, all at `at`, one
## `add_enemy_to_arena` call each — the horde fixture (D-GROUP). The ordinal in
## each id is bumped once per call, so two calls for the same archetype in one
## test (an in-range group plus a straggler sharing its key) never collide on
## `actor_id`. The caller wraps each member in `auto_free()`, as with
## `add_enemy_to_arena`.
static func add_hostile_group(
	arena: Arena, archetype: String, speed: float, count: int, at: Vector2
) -> Array[EnemySquare]:
	_hostile_group_ordinal += 1
	var members: Array[EnemySquare] = []
	for index: int in count:
		var actor_id := "%s:group%d:%d" % [archetype, _hostile_group_ordinal, index]
		var member := add_enemy_to_arena(arena, actor_id, at)
		member.archetype = archetype
		member.speed = speed
		members.append(member)
	return members


## Telegraph to resolved attack in one call, returning the shape that landed.
## Two suites had grown their own copy of this with divergent signatures — one
## reading the suite's own fields and returning the shape, one taking its bodies
## as arguments and returning nothing — so the shared version takes the bodies
## and returns the shape, and a caller that only wants the state change ignores
## the return.
##
## The trailing single-frame tick is what carries the square out of RESOLVE and
## into COOLDOWN; without it the cycle is only half run.
static func run_one_attack_cycle(enemy: EnemySquare, player: PlayerActor, tier: int = 0) -> String:
	enemy.begin_telegraph(tier, player)
	var shape := enemy.next_shape
	enemy.tick(enemy.telegraph_params.ms_for_tier(tier) / 1000.0)
	enemy.tick(1.0 / 60.0)
	return shape


## `n` turn-consuming decisions, each one the arena's player resolving `observe`
## against `actor` — a `TURN_ACTIONS` verb, so it advances `Arena.turn_index`
## through the same `VerbController._resolve()` hook a real press does. The
## observe does not have to land: a downed player or a dead body refuses it, and
## the decision still spends the turn.
static func resolve_turn_consuming_decisions(arena: Arena, actor: Actor, n: int) -> void:
	var player: PlayerActor = null
	for child in arena.actors.get_children():
		if child is PlayerActor:
			player = child as PlayerActor
			break
	assert(player != null, "resolve_turn_consuming_decisions needs a player in the arena")
	for _decision: int in n:
		player.verb_controller.resolve("observe", {"target": actor})


## Advances one complete physics frame, including the idle/process pass that
## follows it. `physics_frame` resumes a caller before the tree propagates the
## physics step, so awaiting it alone can observe state before `_process()`;
## this pairing is the deterministic test idiom from #307/#311 and fixes the
## downed-panel timing gap in #351.
static func advance_one_physics_frame(suite: Node) -> void:
	await suite.get_tree().physics_frame
	await suite.get_tree().process_frame


## Stands `player` up clean at `ceiling` and downs it with one blow from
## `killer_id`, so a case starts from the same entry into the downed panel
## (D-DOWNED) whichever suite it lives in. The default blow is far past any
## fixture's ceiling, so a single call is always the emptying one. Takes the
## calling suite for the reason `assert_color` does: the assertion methods are
## instance methods on `GdUnitTestSuite`, which this class does not extend.
static func down_player(
	suite: GdUnitTestSuite,
	player: PlayerActor,
	ceiling: float,
	killer_id: String = "enemy:downer",
	killing_blow: float = 1.0e6,
) -> void:
	player.is_downed = false
	player.hp_max = ceiling
	player.hp = ceiling
	player.take_damage(killing_blow, killer_id)
	suite.assert_bool(player.is_downed).is_true()


## Arms `player`'s next downing to empty will and to roll `hijack_chance` for the
## death-vs-hijack branch (D-RATCHET, #376), on a ceiling roomy enough that
## `_check_downed_afford_or_die` does not kill it. Returns the params it set, for
## cases that read `downing_break_hijack_state` or `hijack_stand_hp` afterwards.
## Does not land the blow.
static func empty_will_on_next_downing(
	player: PlayerActor, hijack_chance: float = 1.0
) -> DownedPanelParams:
	var params := player.downed_panel_params
	params.downing_break_hijack_chance = hijack_chance
	params.downing_will_cost_base = player.will_max
	params.downing_will_cost_cap = player.will_max
	player.hp_max = ROOMY_CEILING
	player.hp = ROOMY_CEILING
	return params


## D-STAND (RFC 0015 D1) setup: downs `player` to a ROOMY_CEILING by a blow from a
## fresh enemy `downer_id` placed in reach, then sets that enemy to 1 hp so a
## landed aggress kills it. Stops short of the aggress request so each caller can
## read its counters first. `aggress_chance` is set to 1.0 and the stand odds to
## `stand_chance`. Returns the downer.
static func down_beside_one_hp_downer(
	suite: GdUnitTestSuite,
	arena: Arena,
	player: PlayerActor,
	downer_id: String,
	stand_chance: float,
) -> EnemySquare:
	var downer: EnemySquare = suite.auto_free(
		add_enemy_to_arena(arena, downer_id, Vector2(30.0, 0.0))
	)
	player.downed_panel_params.aggress_chance = 1.0
	player.downed_panel_params.aggress_stand_chance = stand_chance
	down_player(suite, player, ROOMY_CEILING, downer_id)
	downer.hp = 1.0
	return downer


## `down_player`'s hijack-branch counterpart (D-RATCHET, #376): the downing cost
## empties the bar and the roll always hijacks, so one blow from `downer_id`
## stands `player` back up as a break instead of downing or killing it. Without
## these params the same blow kills the body. Built on
## `empty_will_on_next_downing`. It cannot share `down_player`'s
## `is_downed == true` postcondition, because the hijack clears `is_downed`
## inside the same `take_damage` call; and it needs no suite, so it closes on a
## plain `assert()`, as `resolve_turn_consuming_decisions` does.
static func hijack(player: PlayerActor, downer_id: String = "enemy:downer") -> void:
	empty_will_on_next_downing(player)
	player.is_downed = false
	player.take_damage(1.0e6, downer_id)
	assert(
		not player.is_downed and not player.is_dead and not player.will_break_state.is_empty(),
		"hijack left the body downed, dead or unbroken"
	)


## The deadline-driven death beat every death-adjacent suite needs: back-dates
## `GameOverFlow.death_deadline_ms` past `Time.get_ticks_msec()` so
## `Arena._physics_process` reaches `respawn_after_death()` — which rebirths in
## place or ends the run, both in that same frame — without a real 1.5s wait.
## `SceneTree.physics_frame`
## fires immediately *before* the step, so awaiting it once resumes ahead of
## `Arena._physics_process`; the second await carries the whole frame, deferred
## frees included. Takes a bare `Node` rather than `GdUnitTestSuite`, like
## `settle_engine_clock` — nothing here needs an assertion method, only
## `get_tree()`.
static func finish_death(suite: Node, arena: Arena) -> void:
	arena.game_over.death_deadline_ms = Time.get_ticks_msec() - 1
	await advance_one_physics_frame(suite)


## The run a finished one restarts into, after `GameOverScreen.restart` reloads
## the scene: a fresh arena whose `start_run` reads an ordinary listen-server
## relaunch exactly as `GameBootstrap._ready` does, then each of `bodies` spawned
## again under its old id and owner and armed the way `FloorSpawner.spawn_player`
## arms a body. `SkillLedger` is an autoload, so what each body kept survives
## this as it survives the real reload. Returns the new bodies in `bodies`' order;
## `Arena.containing` reaches the new run from any of them.
static func relaunch_run(
	suite: GdUnitTestSuite, bodies: Array[PlayerActor], seed: int = 20260925
) -> Array[PlayerActor]:
	var arena: Arena = suite.auto_free(make_arena())
	suite.add_child(arena)
	var relaunch := {"mode": GameBootstrap.LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT}
	arena.run_state.start_run(
		seed,
		GameBootstrap.origin_armed(relaunch, GameBootstrap.suppress_intro),
		GameBootstrap.origin_joiners_armed(relaunch, GameBootstrap.suppress_intro)
	)
	var reborn: Array[PlayerActor] = []
	for body: PlayerActor in bodies:
		var next: PlayerActor = suite.auto_free(make_player(body.actor_id))
		next.owner_peer_id = body.owner_peer_id
		arena.actors.add_child(next, true)
		arena.run_state._arm_origin_for(next)
		next.local_surfaces.ensure_origin_flow()
		reborn.append(next)
	return reborn


static func make_npc(actor_id: String = "npc:test") -> NPCSquare:
	var npc: NPCSquare = load(NPC_SCENE).instantiate()
	npc.actor_id = actor_id
	return npc


## Mirrors `add_enemy_to_arena` — same three positional arguments, same
## `arena.actors.add_child` shape — with the optional persona applied through
## the same field copy `Arena.spawn_npc` performs, so a suite asserting persona
## carry-through and one asserting the spawn path cannot drift apart.
static func add_npc_to_arena(
	arena: Arena, actor_id: String, at: Vector2, persona: Dictionary = {}
) -> NPCSquare:
	var npc: NPCSquare = make_npc(actor_id)
	arena.actors.add_child(npc, true)
	npc.global_position = at
	if not persona.is_empty():
		npc.apply_persona(persona)
	return npc


## One small persona document for tests that need a real death line without
## duplicating the floor contract shape in each suite.
static func make_persona(persona_id: String, name: String) -> Dictionary:
	return {
		"id": persona_id,
		"name": name,
		"room": "room:0",
		"archetype": "lamplighter",
		"text": "%s keeps the lamps." % name,
		"rumors": [],
		"disposition": 0.0,
		"will_max": 40,
		"hp_max": 40,
	}


## The silent counterpart to `ContractFixtures.load_doc`, which asserts through the suite:
## promoted here so the three floor suites do not each hand-roll fixture I/O.
## Returns an empty dictionary when the path is unreadable or not an object —
## the caller asserts, since `GdUnitTestSuite`'s assertions are deliberately not
## available to this class.
static func make_floor_doc(path: String) -> Dictionary:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {}
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	if not parsed is Dictionary:
		return {}
	return parsed


## A bar's fill/track colour, read back off the theme override `_style_bars()`
## installed. Shared rather than private to one suite: every suite that asserts
## on a bar's colour needs the same stylebox lookup.
static func fill_color(actor: Actor, bar: String) -> Color:
	return stylebox_color(actor, bar, "fill")


static func track_color(actor: Actor, bar: String) -> Color:
	return stylebox_color(actor, bar, "background")


static func stylebox_color(actor: Actor, bar: String, box: String) -> Color:
	var style := (actor.get_node(bar) as ProgressBar).get_theme_stylebox(box) as StyleBoxFlat
	return Color.TRANSPARENT if style == null else style.bg_color


## Component-wise rather than `is_equal`: a tinted fill is the result of a lerp,
## so an exact-equality assertion would pin float arithmetic rather than colour.
## Takes the calling suite because `assert_float` and `override_failure_message`
## are instance methods on `GdUnitTestSuite`, which this class does not extend.
static func assert_color(
	suite: GdUnitTestSuite, actual: Color, expected: Color, message: String
) -> void:
	suite.assert_float(actual.r).override_failure_message(message).is_equal_approx(
		expected.r, 0.002
	)
	suite.assert_float(actual.g).override_failure_message(message).is_equal_approx(
		expected.g, 0.002
	)
	suite.assert_float(actual.b).override_failure_message(message).is_equal_approx(
		expected.b, 0.002
	)


## The suite-wide teardown invariant (#151): the viewport's input-handled flag
## is process-wide (Godot's, not gdUnit4's) and is only cleared by the next real
## `Viewport.push_input()` — a suite that reaches a handler directly, calling
## `_unhandled_input()`/`_gui_input()` rather than routing through
## `push_input()` as `ui/`'s thirteen `set_input_as_handled()` call sites can be
## driven either way, leaves it set for whichever suite gdUnit4's
## directory-order scan runs next (#145, #164). One inert event through the same
## path puts it back the way the engine would. Call this as the last line of
## every suite's `after_test()`.
##
## Also carries the sibling invariant (#223): the `OracleLink` autoload must be
## idle when a suite ends, checked by `assert_oracle_link_idle`. It rides this
## seam for the same reason the flag does -- one edit reaches every suite, and a
## future suite cannot forget it.
##
## Takes the calling suite for the reason `assert_color` does: the assertion
## methods are instance methods on `GdUnitTestSuite`, which this class does not
## extend.
static func assert_input_flag_clear(suite: GdUnitTestSuite) -> void:
	suite.get_viewport().push_input(InputEventAction.new())
	(
		suite
		. assert_bool(suite.get_viewport().is_input_handled())
		. override_failure_message("left the viewport's input-handled flag set for the next suite")
		. is_false()
	)
	assert_oracle_link_idle(suite)
	# R7: the account's seen-memory is process-wide too, and is forgotten here.
	RunAccount.forget_seen()


## One key event, the shape a real keyboard delivers: `keycode` and
## `physical_keycode` both set, so a handler reading either one sees `key`.
## Build it directly for an echo (`event.echo = true`); `press` and `release`
## are the common case.
static func key_event(key: Key, pressed: bool) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = key
	event.physical_keycode = key
	event.pressed = pressed
	return event


## Pushes a press of `key` through `suite`'s viewport, the path a real key takes.
## Takes the suite for the reason `advance_one_physics_frame` does: `get_viewport()`
## is the caller's.
static func press(suite: Node, key: Key) -> void:
	suite.get_viewport().push_input(key_event(key, true))


## The release that pairs with `press`.
static func release(suite: Node, key: Key) -> void:
	suite.get_viewport().push_input(key_event(key, false))


## Awaits process frames until engine delta is tracking the wall clock again,
## for a suite whose subject mixes the two: an afterimage spaced on
## `Time.get_ticks_msec()` but faded by a `Tween`, a wait on a `SceneTreeTimer`.
##
## The engine does not always hand a long frame its whole length as delta. After
## a run of steady frames it clamps that frame's step and banks the rest, then
## pays the bank out on the next frame or two, so one ~12ms frame can report ~95ms
## of delta. gdUnit4 runs every test that never awaits inside a single frame, so a
## suite that ends in a run of those, plus the switch to the next suite, is
## exactly such a frame, and the bank is paid out inside the next suite's first
## test (#257). Nothing in the game's state carries between the two; the engine's
## clock does. Bounded, so a host that never settles fails the suite's own
## assertions rather than hanging it.
static func settle_engine_clock(suite: Node) -> void:
	var in_step := 0
	var last_us := Time.get_ticks_usec()
	for _frame: int in CLOCK_SETTLE_MAX_FRAMES:
		await suite.get_tree().process_frame
		var now_us := Time.get_ticks_usec()
		var wall_ms := (now_us - last_us) / 1000.0
		last_us = now_us
		var delta_ms := suite.get_process_delta_time() * 1000.0
		in_step = in_step + 1 if absf(delta_ms - wall_ms) <= CLOCK_SETTLE_TOLERANCE_MS else 0
		if in_step >= CLOCK_SETTLE_FRAMES_IN_STEP:
			return


## Puts the `OracleLink` autoload back to its offline default -- no link, the real
## socket factory -- and reports whether a link was live when it started. The
## single home of this teardown idiom, so a suite that configures a stub link
## tears it down here rather than with a hand-written copy.
static func reset_oracle_link() -> bool:
	var was_live: bool = OracleLink.is_active()
	OracleLink.shutdown()
	OracleLink.peer_factory = OracleLink.default_peer_factory()
	return was_live


## The suite-wide teardown invariant for the link (#223): an autoload outlives
## every suite, so a suite that leaves it configured turns every later suite's
## level-up menu into the 20s LISTENING wait (`RunLevelUp._offer_presentation`)
## and parks the offline full-run bot behind it. Heals as it checks, on purpose:
## only the suite that leaked fails, rather than the leak cascading into every
## suite after it, and a silent heal would hide the leaker.
static func assert_oracle_link_idle(suite: GdUnitTestSuite) -> void:
	(
		suite
		. assert_bool(reset_oracle_link())
		. override_failure_message(
			(
				"left OracleLink configured for the next suite "
				+ "(a live link turns every level-up menu into the 20s LISTENING wait)"
			)
		)
		. is_false()
	)


## The only way a test boots `GameBootstrap` and lets its `_ready()` run. A literal
## 7777 (`GameBootstrap.DEFAULT_PORT`, which is what `_ready()` takes when nothing
## hands it a port) collides with a game server already running on this machine
## and silently changes what the suite does (#244), so the node is given `port` on
## its command line instead. Port 0 is a literal on purpose, the same as
## `NetLoopback`: it asks the OS for a free one. Fails the calling test, naming the
## port, if the game did not bind or bound `DEFAULT_PORT` anyway.
##
## Takes the calling suite for the reason `assert_input_flag_clear` does. The node
## is added to `root`, which the caller owns and frees. `extra_args` rides after
## the port, for a case about what a launch switch does to the booted game.
## `display_name` fakes `DisplayServer.get_name()` (every suite runs `--headless`),
## for a case about what a real display changes; empty means the real one.
static func boot_game(
	suite: GdUnitTestSuite,
	root: Node,
	port: int = 0,
	extra_args := PackedStringArray(),
	display_name := ""
) -> GameBootstrap:
	var bootstrap := GameBootstrap.new()
	var args := PackedStringArray(["--port=%d" % port])
	args.append_array(extra_args)
	bootstrap.use_launch_args(args)
	if not display_name.is_empty():
		bootstrap.use_display_name(display_name)
	root.add_child(bootstrap)
	assert_game_listening(suite, bootstrap, port)
	return bootstrap


## Runs exactly one assertion, on purpose: `assert_failure` decides a helper failed
## by the last assertion it saw, because every passing gdUnit4 assertion emits
## `gdunit_set_test_failed(false)` and so clears an earlier failure. A second
## assertion here, before or after this one, would make the negative test in
## `test_game_bootstrap_listen.gd` unable to catch this failure.
##
## Also fails when the game bound `DEFAULT_PORT`, whatever was asked for: that is
## the port a running game server holds.
static func assert_game_listening(
	suite: GdUnitTestSuite, bootstrap: GameBootstrap, requested_port: int
) -> void:
	var listening := (
		bootstrap.listen_port > 0 and bootstrap.listen_port != GameBootstrap.DEFAULT_PORT
	)
	(
		suite
		. assert_bool(listening)
		. override_failure_message(
			(
				"game did not listen: requested port %d, got listen_port %d, listen_error %s"
				% [requested_port, bootstrap.listen_port, error_string(bootstrap.listen_error)]
			)
		)
		. is_true()
	)


static func make_movement_component() -> MovementComponent:
	var component := MovementComponent.new()
	component.movement_params = MovementParams.new()
	return component


static func make_mana_component() -> ManaComponent:
	var component := ManaComponent.new()
	component.mana_params = ManaParams.new()
	component.reset()
	return component


## Sibling of `make_mana_component`: the body pool a verb now spends (RFC 0015 B1).
static func make_body_component() -> BodyComponent:
	var component := BodyComponent.new()
	component.body_params = BodyParams.new()
	component.reset()
	return component


## Sibling of `make_mana_component`, in the same shape and for the same reason:
## a bare component with its own params, so a suite asserting on exhaustion does
## not have to stand a whole actor up.
static func make_exhaustion_component() -> ExhaustionComponent:
	var component := ExhaustionComponent.new()
	component.exhaustion_params = ExhaustionParams.new()
	component.reset()
	return component


## Drops `actor` a full pool into the red and seeds the run so its next red roll
## is a known failure. Returns false when no seed in range produced one, which a
## caller should assert on rather than ignore.
##
## "Pinned" means the draw is known, never that the roll is stubbed — the roll is
## usually the thing under test. A full pool of deficit puts the chance at its
## 0.2 floor, so the search below finds a failing seed almost immediately, and it
## asks the same generator `VerbController` will ask rather than a parallel one.
##
## The mirror case needs no helper: an actor whose pool simply cannot cover the
## cost, with no deficit yet, has a chance of exactly 1.0 and always succeeds.
##
## `pool` picks the pool that goes into the red. Body is the default, so every
## existing caller is unchanged. Body mode also drains mana, so the fallback cannot
## pay for the verb; mana mode leaves the caller's body level alone (infused row 8).
static func pin_failed_red_roll(
	arena: Arena, actor: Actor, limit: int = 5000, pool: String = BodyComponent.POOL
) -> bool:
	if pool == BodyComponent.POOL:
		actor.body_component.current = -actor.body_component.body_params.max_body
		drain_mana(actor)
	else:
		actor.mana_component.current = -actor.mana_component.mana_params.max_mana
	actor.exhaustion_component.reset()
	var key := "%s|red|%d" % [actor.actor_id, actor.verb_controller._sequence]
	var chance := RedRoll.chance(RedRoll.PCT_MAX)
	for candidate in range(1, limit):
		arena.run_state.run_seed = candidate
		if arena.run_state.rng_for(key).randf() >= chance:
			return true
	return false


## Makes this actor's next red roll an impossibility rather than a low
## probability, by driving steeper odds to its own extreme: the checkpoint fires
## with certainty and takes the chance to zero. Needs no run seed, so it is the
## one to reach for from a bare fixture with no arena behind it — at the cost of
## perturbing the actor's own tunables, so a case asserting the recorded `chance`
## wants `pin_failed_red_roll` instead.
static func force_red_failure(actor: Actor) -> void:
	var params := actor.exhaustion_component.exhaustion_params
	params.onset_ramp = 1.0
	params.steeper_odds_delta = -1.0
	params.steeper_odds_floor = 0.0
	actor.exhaustion_component.current = params.steeper_odds_at + 1.0
	actor.body_component.current = 0.0
	drain_mana(actor)


## Drops `actor`'s mana one full pool into the red, so a verb it cannot pay in
## body has no mana to fall back on. A red roll fixture that means "neither pool
## pays" must drain both pools; the body-only fixtures predate the fallback.
static func drain_mana(actor: Actor) -> void:
	actor.mana_component.current = -actor.mana_component.mana_params.max_mana


## One dodge on any body, with the cooldown and the pool cleared first so the
## gate cannot refuse it: a refused dodge never reaches `_apply`, and what the
## callers assert on is what a *resolved* dodge folds.
static func resolve_dodge(body: Actor) -> Dictionary:
	body.cooldowns.clear()
	body.mana_component.reset()
	body.body_component.reset()
	body.verb_momentum_component.reset()
	return body.verb_controller.resolve(VerbParams.DODGE, {})


## The three dodges that complete `dodge_burst`'s pattern in history, leaving the
## next verb as the first one that resolves with a matching trigger behind it.
static func prime_dodge_burst(body: Actor) -> void:
	for _index in 3:
		resolve_dodge(body)


## The minimal ctx the contract accepts, so a suite only states the fields it
## is actually asserting on.
static func make_ctx(overrides: Dictionary = {}) -> Dictionary:
	var ctx := {
		"hp_pct": 100.0,
		"mana_pct": 100.0,
		"exhaustion": 0.0,
		"target_kind": "none",
		"target_will_pct": null,
		"distance": 0.0,
		"enemies_in_range": 0,
		"ms_since_last_verb": 0,
		ContractLoader.LAST_VERBS_FIELD: [null, null, null],
		"telegraph_tier": 0,
		"floor": 0,
	}
	for key in overrides:
		ctx[key] = overrides[key]
	return ctx


static func make_event(overrides: Dictionary = {}) -> Dictionary:
	var event := {
		ContractVocabulary.EVENT_ID_FIELD: "test-event",
		ContractVocabulary.EVENT_TICKS_FIELD: 0,
		ContractVocabulary.EVENT_ACTOR_TURN_FIELD: 0,
		ContractVocabulary.EVENT_ACTOR_FIELD: "player:test",
		ContractVocabulary.EVENT_VERB_FIELD: "observe",
		ContractVocabulary.EVENT_OUTCOME_FIELD: "success",
		ContractVocabulary.EVENT_TARGET_FIELD: null,
		ContractVocabulary.EVENT_OBSERVERS_FIELD: [],
		ContractVocabulary.EVENT_CTX_FIELD: make_ctx(),
	}
	for key in overrides:
		event[key] = overrides[key]
	return event


## The minimal Skill the contract accepts, so a suite only states the fields it
## is actually asserting on — the same shape `make_event` gives Events.
static func make_skill(overrides: Dictionary = {}) -> Dictionary:
	var skill := {
		"id": "skill:test",
		"name": "Tide Step",
		"flavor": "The roll that outlasts the swing.",
		"lineage": [],
		"trigger": "dodge_burst",
		"effects":
		[
			{
				"target": "verb.dodge.cooldown_turns",
				"op": "add",
				"value": 1,
				"when": null,
				"duration": "instant",
			}
		],
		"costs": {},
		"decay_class": "normal",
		"provenance":
		{
			"motif_id": "motif:test",
			"event_ids": ["test-event"],
			"prompt_hash": "sha256:8f1c0b2d4e6a7931",
		},
		"proficiency": 0,
	}
	for key in overrides:
		skill[key] = overrides[key]
	return skill


## A `make_skill` carrying `effects`, at full proficiency so the proficiency
## scale is 1.0 and every fold is the authored number. `overrides` lands last, so
## a caller can still change the trigger, the costs or the effects themselves.
static func make_effect_skill(effects: Array, overrides := {}) -> Dictionary:
	var base := {"proficiency": 100.0, "effects": effects}
	for key in overrides:
		base[key] = overrides[key]
	return make_skill(base)


## A contract-valid `shape` effect (RFC 0012 proposal): exactly its six required keys,
## riding dodge; `overrides` lands last.
static func make_shape_effect(overrides := {}) -> Dictionary:
	var effect := {
		"form": "shape",
		"verb": "dodge",
		"damage_type": "heat",
		"radius": 6,
		"intensity": 40,
		"duration_ticks": 2100,
	}
	for key in overrides:
		effect[key] = overrides[key]
	return effect


## Grants `actor` a full-proficiency `make_effect_skill` carrying `effects`; the
## caller asserts the return.
static func grant_to(actor: Actor, effects: Array, skill_id := "skill:shape") -> bool:
	return SkillLedger.apply_grant(actor.actor_id, make_effect_skill(effects, {"id": skill_id}))


## Floor 0's document with `ambient` set to `ambient`, or with none at all for null.
static func overlay_floor_doc(ambient: Variant) -> Dictionary:
	var doc := make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
	if ambient != null:
		doc["ambient"] = ambient
	return doc


## A point well inside the overlay lattice `cell`, clear of its edges.
static func cell_center(cell: Vector2i) -> Vector2:
	return (Vector2(cell) + Vector2(0.5, 0.5)) * Arena.TILE_PX


## Moves `arena`'s run clock to `tick` by hand (D-CLOCK), for expiry cases.
static func set_tick(arena: Arena, tick: int) -> void:
	arena.turn_controller.current_tick = tick


## The observe window `observer` would have left on `target`, stamped the way the
## verb does: a deadline `observed_by_ttl_ms` ticks past the run clock's reading.
static func stamp_observed(observer: PlayerActor, target: Actor) -> void:
	target.mark_observed_by(
		observer.actor_id, observer.verb_controller.social_params.observed_by_ttl_ms
	)


## The shipped `dodge_burst` motif, transcribed from
## `oracle/isekai_oracle/motifs/dodge_burst.yaml` — three dodges inside three
## of the body's own turns. Stated here rather than read out of `MotifCatalog` so a suite that
## asserts the catalog agrees with the shipped YAML has an independent second
## reading to compare against.
static func make_motif(overrides: Dictionary = {}) -> Dictionary:
	var motif := {
		"id": "dodge_burst",
		"kind": "frequency",
		"threshold": 10,
		"decay_half_life_s": 90,
		"pattern": {"verb": "dodge", "count": 3, "span_turns": 3},
	}
	for key in overrides:
		motif[key] = overrides[key]
	return motif


## The shipped `dodge_then_strike` motif, transcribed from
## `oracle/isekai_oracle/motifs/dodge_then_strike.yaml` — a dodge then a strike
## within one of the body's own turns.
static func make_dodge_then_strike_motif() -> Dictionary:
	return make_motif(
		{
			"id": "dodge_then_strike",
			"kind": "sequence",
			"threshold": 12,
			"decay_half_life_s": 120,
			"pattern":
			{
				"steps": [{"verb": VerbParams.DODGE}, {"verb": VerbParams.STRIKE}],
				"max_gap_turns": 1,
			},
		}
	)


## One pending pick for this body only, presented — the same two steps
## `RunState._record_hostile_defeat` performs once XP crosses a threshold. Called
## on the authority's `arena`, whose run must be active. Returns `player`'s own
## screen; a remote body has none in reach here, so it is null for one, and that
## body's menu opens on its own peer when `RunLevelUp`'s RPC lands.
static func open_level_up(arena: Arena, player: PlayerActor) -> LevelUpScreen:
	owe_level_up(arena, player)
	arena.run_level_up._present_level_up_screens()
	return player._level_up_screen()


## Sets how many level-up picks `player`'s body owes (#610), erasing its key for
## zero as `RunLevelUp` does. Presents nothing; `open_level_up` presents.
static func owe_level_up(arena: Arena, player: PlayerActor, count := 1) -> void:
	if count <= 0:
		arena.run_state.level_ups_pending.erase(player.actor_id)
	else:
		arena.run_state.level_ups_pending[player.actor_id] = count


## Expires `actor_id`'s listening deadline on the wall clock, so the next
## `RunLevelUp._physics_process` falls its menu back to canned. The open stamp
## goes back by the whole wait too, so the fallback line reports a real elapsed.
static func back_date_listening(arena: Arena, actor_id: String) -> void:
	var state: Dictionary = arena.run_level_up._offer_state[actor_id]
	state["listening_until_ms"] = Time.get_ticks_msec() - 1
	state["listening_opened_ms"] = (
		Time.get_ticks_msec() - arena.run_level_up._listening_deadline_ms
	)


## Expires `actor_id`'s wait for its oracle grant on the wall clock, so the next
## `RunLevelUp._physics_process` falls its menu back to canned.
static func back_date_grant(arena: Arena, actor_id: String) -> void:
	var pending: Dictionary = arena.run_level_up._awaiting_oracle_grant[actor_id]
	pending["requested_at_ms"] = Time.get_ticks_msec() - RunLevelUp.GRANT_TIMEOUT_MS


## The ids of the canned upgrades a menu would show right now.
static func canned_ids(arena: Arena) -> Array:
	var ids: Array = []
	for choice: Dictionary in RunUpgrades.level_up_choices(arena.run_state):
		ids.append(String(choice["id"]))
	return ids


## Adds a player body under `arena`, freed with `suite`. Takes the suite for the
## reason `relaunch_run` does: `auto_free()` is an instance method on it.
static func add_player_to_arena(
	suite: GdUnitTestSuite, arena: Arena, actor_id: String
) -> PlayerActor:
	var player: PlayerActor = suite.auto_free(make_player(actor_id))
	arena.actors.add_child(player, true)
	return player


## `open_level_up`, then one `OracleLink` poll, then asserts `player`'s screen
## exists. For a suite whose link is live and so must see the offer request go out.
static func open_level_up_on_link(
	suite: GdUnitTestSuite, arena: Arena, player: PlayerActor
) -> LevelUpScreen:
	open_level_up(arena, player)
	OracleLink.poll(LINK_TICK)
	var screen := player._level_up_screen()
	suite.assert_bool(screen != null).is_true()
	return screen


## `front` at the head of one fight and `behind` queued after it, both beside one
## inert hostile freed with `suite`, with the turn clock on. Bodies join before
## they owe: an owing body is not admitted. Takes the suite for `auto_free()` and
## the assertion, which are instance methods on `GdUnitTestSuite`.
static func two_body_fight(
	suite: GdUnitTestSuite, arena: Arena, front: PlayerActor, behind: PlayerActor
) -> TurnBasedCombat:
	var turns := arena.turn_controller
	turns.enabled = true
	front.global_position = Vector2.ZERO
	behind.global_position = Vector2(0.0, 40.0)
	var enemy: EnemySquare = suite.auto_free(
		add_enemy_to_arena(arena, "enemy:beat", Vector2(40.0, 0.0))
	)
	enemy.process_mode = Node.PROCESS_MODE_DISABLED
	turns._begin_or_join_battle(front)
	turns._begin_or_join_battle(behind)
	suite.assert_object(turns._turn_player).is_same(front)
	return turns


## Expires `arena`'s undecided front turn now (#635): one authority frame arms
## the idle bound, the next is its last. Direct calls, never a 30 s wait.
static func expire_idle_turn(arena: Arena) -> void:
	var turns := arena.turn_controller
	turns._physics_process(0.0)
	turns._idle_bound._frames_left = 1
	turns._physics_process(0.0)


## The offer id `run_level_up` holds for `actor_id`, or empty when it holds none.
static func live_offer_id(run_level_up: RunLevelUp, actor_id: String) -> String:
	var state: Dictionary = run_level_up._offer_state.get(actor_id, {})
	return String(state.get("offer_id", ""))


## Positions `mover` so `mover.edge_distance_to(anchor)` reports exactly
## `gap_px`, along +x from `anchor`. Computed from the real half-extents rather
## than a hardcoded coordinate, so a change to the body's size moves the test
## with the code instead of quietly invalidating what it claims to pin.
static func place_at_edge_gap(mover: Actor, anchor: Actor, gap_px: float) -> void:
	var origin_gap := gap_px + anchor.half_extent() + mover.half_extent()
	mover.global_position = anchor.global_position + Vector2(origin_gap, 0.0)


## Starts recording every line the engine logs, `print()` included, so a test can
## assert a log line that was actually reached rather than only its builder.
## Pair it with `stop_log_capture` in `after_test`: the engine holds the logger
## until it is removed, so a leaked one would record another suite's output.
static func start_log_capture() -> LogCapture:
	var capture := LogCapture.new()
	OS.add_logger(capture)
	return capture


static func stop_log_capture(capture: LogCapture) -> void:
	if capture != null:
		OS.remove_logger(capture)


## A `Logger` that keeps what it is told, stripped of its trailing newline.
class LogCapture:
	extends Logger

	var lines: PackedStringArray = []

	func _log_message(message: String, _error: bool) -> void:
		lines.append(message.strip_edges())

	## Every captured line containing `needle`.
	func matching(needle: String) -> PackedStringArray:
		var found := PackedStringArray()
		for line in lines:
			if needle in line:
				found.append(line)
		return found
