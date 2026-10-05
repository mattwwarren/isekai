class_name TestSupport
extends RefCounted

## Shared construction for the B1 suites. Not a test suite itself — gdUnit4
## only collects `GdUnitTestSuite` subclasses.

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
## `FloorSpawner.spawn_actor_id`'s id for the one hostile `make_hostile_spawn("room:1",
## 0, 1, ...)` puts in `room:1`'s first entry and first index -- the fixture
## `make_two_room_floor_doc` (`test_meditation.gd`, `test_neutral_ground.gd`,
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

## Bumped once per `add_hostile_group` call so every call mints fresh ids.
static var _hostile_group_ordinal := 0


## Every `.gd` file under `path`, appended to `found`, except anything under a
## `skipped` prefix. The whole-tree source sweeps (`test_no_wall_clock_in_gameplay`,
## `test_verb_id_literals`) share this walk.
static func collect_gd_files(path: String, skipped: Array, found: Array[String]) -> void:
	for skipped_path: String in skipped:
		if path.begins_with(skipped_path):
			return
	var dir := DirAccess.open(path)
	if dir == null:
		return
	for file_name: String in dir.get_files():
		if file_name.ends_with(".gd"):
			found.append(path.path_join(file_name))
	for dir_name: String in dir.get_directories():
		collect_gd_files(path.path_join(dir_name), skipped, found)


## `[code, comment]`: everything before the first `#` outside a string literal,
## and everything from it on (empty when the line has none).
static func split_comment(line: String) -> Array[String]:
	var quote := ""
	var index := 0
	while index < line.length():
		var character := line[index]
		if not quote.is_empty():
			if character == "\\":
				index += 1
			elif character == quote:
				quote = ""
		elif character == '"' or character == "'":
			quote = character
		elif character == "#":
			return [line.substr(0, index), line.substr(index)]
		index += 1
	return [line, ""]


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


## Spawns an enemy into `arena` at `at`. `auto_free()` lives on
## `GdUnitTestSuite`, which this class deliberately does not extend (see
## `NetLoopback` above), so the caller is the one that wraps the return value
## in `auto_free()`.
static func add_enemy_to_arena(arena: Arena, actor_id: String, at: Vector2) -> EnemySquare:
	var enemy: EnemySquare = make_enemy(actor_id)
	arena.actors.add_child(enemy, true)
	enemy.global_position = at
	return enemy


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
## observe does not have to land: a downed `actor` refuses it, and the decision
## still spends the turn.
static func resolve_turn_consuming_decisions(arena: Arena, actor: Actor, n: int) -> void:
	var player: PlayerActor = null
	for child in arena.actors.get_children():
		if child is PlayerActor:
			player = child as PlayerActor
			break
	assert(player != null, "resolve_turn_consuming_decisions needs a player in the arena")
	for _decision: int in n:
		player.verb_controller.resolve("observe", {"target": actor})


## A body downed by a bare `take_damage` — outside any decision — is stamped for
## the decision it would have landed in (D-DOWNED), so falling it through takes
## two advances: that one, then the next. For suites with no player to decide.
static func fall_through_downed(arena: Arena) -> void:
	arena.on_turn_consumed()
	arena.on_turn_consumed()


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
		arm_origin_and_attach(arena, next)
		reborn.append(next)
	return reborn


## Arms `player`'s First Loan the way `FloorSpawner.spawn_player` does, then runs
## the retry the body's first physics tick makes (`ensure_origin_flow`), so the
## opening layer is attached the way it is in a running game. Returns whether the
## authority armed the body.
static func arm_origin_and_attach(arena: Arena, player: PlayerActor) -> bool:
	var armed := arena.run_state._arm_origin_for(player)
	player.local_surfaces.ensure_origin_flow()
	return armed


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


## One floor-document `spawns` entry for an anonymous hostile body, the shape
## `Arena._dispatch_spawns` reads. `persona_id` is present and null rather than
## absent: the floor schema requires the key on every spawn and lets only its
## value be null, which is what an anonymous body is.
##
## The toughness defaults are `Actor`'s own, so a suite that does not care about
## D-FODDER reads as it always did. A suite asserting the document's toughness
## actually reaches the body must pass values that are *not* the defaults,
## or the assertion passes whether or not anything reads the spawn entry.
static func make_hostile_spawn(
	room_id: String = "room:0",
	telegraph_tier: int = 0,
	count: int = 1,
	hp_max: int = 100,
	strike_power: int = 12
) -> Dictionary:
	return {
		"room": room_id,
		"actor_kind": "hostile",
		"archetype": "husk",
		"telegraph_tier": telegraph_tier,
		"count": count,
		"persona_id": null,
		"hp_max": hp_max,
		"strike_power": strike_power,
	}


## Floor `floor`'s two-room document: an entry room and a chamber, one hostile
## in the chamber. The checkpoint stands in the entry room on purpose: on floor
## zero that is the hub (D-HUB), which is the only place a meditation lands
## before a floor has been cleared. The hostile stands a room away so it cannot
## put the player in combat by proximity alone.
static func make_two_room_floor_doc(floor: int) -> Dictionary:
	return {
		"id": "floor:test:%d" % floor,
		"world": "test",
		"floor": floor,
		"seed": 1,
		"rooms":
		[
			{"id": "room:0", "kind": "entry", "depth": 0, "w": 12, "h": 8},
			{"id": "room:1", "kind": "chamber", "depth": 1, "w": 12, "h": 8},
		],
		"edges": [["room:0", "room:1"]],
		"spawns": [make_hostile_spawn("room:1", 0, 1)],
		"personas": [],
		"rumors": [],
		"checkpoint": "room:0",
		"heal_on_kill": 1.0,
		"stairs_room": "room:1",
		"respawn_after_ticks": 300_000,
	}


## The checkpoint on the floor currently built into `arena`, or null. Three
## suites had each grown their own identical private copy of this lookup; a
## fourth belongs here rather than beside them.
static func find_checkpoint(arena: Arena) -> Checkpoint:
	return arena.find_child("Checkpoint", true, false) as Checkpoint


## The stairs up on the floor currently built into `arena`, or null on floor
## zero, which has none (D-ASCENT). Sibling of `find_checkpoint`, and named
## rather than matched: `"Stairs"` is the way down and a pattern that caught both
## would answer the wrong question.
static func find_stairs_up(arena: Arena) -> StairsUp:
	return arena.find_child("StairsUp", true, false) as StairsUp


## The read+parse `test_contract_loader.gd` already does for its own fixtures,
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


## `floor`'s hostiles and any boss, fallen under `_dispatch_spawns`' ids, as `_load_local` reads it.
static func record_roster_dead(arena: Arena, floor: int) -> void:
	var loader := arena.floor_loader
	var doc := make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % floor)
	if doc.is_empty():
		assert(loader._local_seed != 0, "configure the loader's seed: 0 falls back to the world's")
		doc = LocalFloorGenerator.build(loader._world_id, floor, loader._local_seed)
	if doc.has("boss"):
		arena.floor_state.record_dead_spawn(floor, FloorSpawner.BOSS_ACTOR_ID)
	for entry: int in doc["spawns"].size():
		var spawn: Dictionary = doc["spawns"][entry]
		var hostile: bool = spawn["actor_kind"] == FloorSpawner.HOSTILE_ACTOR_KIND
		for index in int(spawn["count"]) if hostile else 0:
			var id := arena.floor_spawner.spawn_actor_id(spawn, spawn["room"], entry, index, true)
			arena.floor_state.record_dead_spawn(floor, id)


## Every `contract/fixtures/floor/valid/*.json` path, sorted so a suite that
## iterates them reports failures in a stable order.
static func floor_fixture_paths() -> Array:
	var dir_path := "%s/fixtures/floor/valid" % ContractLoader.contract_dir()
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return []
	var paths: Array = []
	for file_name in dir.get_files():
		if file_name.ends_with(".json"):
			paths.append("%s/%s" % [dir_path, file_name])
	paths.sort()
	return paths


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
static func boot_game(
	suite: GdUnitTestSuite, root: Node, port: int = 0, extra_args := PackedStringArray()
) -> GameBootstrap:
	var bootstrap := GameBootstrap.new()
	var args := PackedStringArray(["--port=%d" % port])
	args.append_array(extra_args)
	bootstrap.use_launch_args(args)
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
static func pin_failed_red_roll(arena: Arena, actor: Actor, limit: int = 5000) -> bool:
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
	actor.mana_component.current = 0.0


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
		"last_verbs": [null, null, null],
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


## The wire `offer` payload a suite feeds a stub peer, built to
## `contract/schema/link_message.json`'s `offer` definition — which is
## `{offer_id, candidates, exhausted}` and nothing else.
##
## Deliberately carries no actor: the frame does not either, so a suite
## establishes the correlation the same way the game does, by calling
## `OracleLink.request_offer(actor_id, ...)` first and feeding back the
## `offer_id` it minted.
static func make_offer_frame(overrides: Dictionary = {}) -> Dictionary:
	var payload := {
		"offer_id": "offer:test",
		"candidates": [make_skill()],
		"exhausted": false,
	}
	for key in overrides:
		payload[key] = overrides[key]
	return payload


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


## One stored taunt as the oracle sends it (D-TAUNT, RFC 0008 A4): the shape of
## each entry in `contract/fixtures/link_message/valid/41_hello_with_taunts.json`
## and `45_refresh_with_taunt.json`. A taunt names its own actor.
static func make_taunt(actor_id: String, floor: int, boss_name: String, text: String) -> Dictionary:
	return {"actor": actor_id, "floor": floor, "boss_name": boss_name, "text": text}


## A hello from the oracle, shaped like `01_hello.json` — or, with `taunts`, like
## `41_hello_with_taunts.json`, the reconnect resend of every taunt still armed.
## An empty list is the key's absence, which is what the schema means by none.
static func make_hello_frame(seq: int, taunts: Array = []) -> Dictionary:
	var payload := {"world": ORACLE_WORLD, "last_ack": 0}
	if not taunts.is_empty():
		payload["taunts"] = taunts
	return {"type": "hello", "seq": seq, "payload": payload}


## The live push of a taunt, shaped like `45_refresh_with_taunt.json`: a refresh
## with no top-level `actor` and no growth fields, since each taunt names its own.
static func make_taunt_refresh_frame(seq: int, floor: int, taunts: Array) -> Dictionary:
	return {"type": "refresh", "seq": seq, "payload": {"floor": floor, "taunts": taunts}}


## One pending level-up, presented — the same two steps
## `RunState._record_hostile_defeat` performs once XP crosses a threshold. Called
## on the authority's `arena`, whose run must be active. Returns `player`'s own
## screen; a remote body has none in reach here, so it is null for one, and that
## body's menu opens on its own peer when `RunLevelUp`'s RPC lands.
static func open_level_up(arena: Arena, player: PlayerActor) -> LevelUpScreen:
	arena.run_state.pending_level_ups = 1
	arena.run_level_up._present_level_up_screens()
	return player._level_up_screen()


## Points `OracleLink` at the stub address and polls once, so it is configured and
## the suite's stubbed peer is connected. The suite's teardown resets it.
static func connect_oracle_link() -> void:
	OracleLink.configure(ORACLE_URL, ORACLE_WORLD, "")
	OracleLink.poll(LINK_TICK)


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


## Feeds `peer` an `offer` frame built from `overrides` (see `make_offer_frame`),
## numbered after what it has been sent, and polls so the link reads it.
static func deliver_offer(peer: StubPeer, overrides: Dictionary) -> void:
	(
		peer
		. deliver(
			{
				"type": ContractLinkChecks.TYPE_OFFER,
				"seq": peer.sent.size() + 1,
				"payload": make_offer_frame(overrides),
			}
		)
	)
	OracleLink.poll(LINK_TICK)


## The frames `peer` was sent whose `type` is `type_name`, in send order.
static func sent_of_type(peer: StubPeer, type_name: String) -> Array:
	var frames: Array = []
	for frame: Dictionary in peer.sent:
		if String(frame["type"]) == type_name:
			frames.append(frame)
	return frames


## The offer id `run_level_up` holds for `actor_id`, or empty when it holds none.
static func live_offer_id(run_level_up: RunLevelUp, actor_id: String) -> String:
	var state: Dictionary = run_level_up._offer_state.get(actor_id, {})
	return String(state.get("offer_id", ""))


## A WebSocketPeer stand-in with only the surface OracleLink actually uses, so a
## drop and a reconnect are a method call rather than a real socket teardown.
class StubPeer:
	extends RefCounted

	var handshake_headers := PackedStringArray()
	var url := ""
	var sent: Array = []
	var state := WebSocketPeer.STATE_CONNECTING

	var _inbox: Array = []

	func connect_to_url(target: String) -> int:
		url = target
		state = WebSocketPeer.STATE_OPEN
		return OK

	func poll() -> void:
		pass

	func get_ready_state() -> int:
		return state

	func get_available_packet_count() -> int:
		return _inbox.size()

	func get_packet() -> PackedByteArray:
		var text: String = _inbox.pop_front()
		return text.to_utf8_buffer()

	func send_text(text: String) -> int:
		sent.append(JSON.parse_string(text))
		return OK

	func close(_code: int = 1000, _reason: String = "") -> void:
		state = WebSocketPeer.STATE_CLOSED

	func deliver(document: Dictionary) -> void:
		_inbox.append(JSON.stringify(document))

	func drop() -> void:
		state = WebSocketPeer.STATE_CLOSED


## A real ENet loopback, not a mock: two independent SceneMultiplayer instances
## on disjoint roots of one SceneTree, so CI exercises the same replication path
## a second Godot instance would (D-AUTH). The port is whatever the OS hands
## back, never a literal, so a parallel run cannot collide with the game's 7777.
## To boot the game itself under test, add it to `server_root` through
## `TestSupport.boot_game`, which does the same for `GameBootstrap`'s own bind.
class NetLoopback:
	extends NodeLoopback

	var server_arena: Arena
	var client_arena: Arena

	func _init(tree: SceneTree) -> void:
		super(tree, Callable(), "", "Net", "NetLoopback")

		# The shared base puts the API on each root before the arena enters it;
		# the arena carries a statically-placed
		# synchronizer (the run clock's, under `TurnBasedCombat`), which
		# registers with whichever API is live when it enters the tree.
		server_arena = TestSupport.make_arena()
		server_root.add_child(server_arena)
		client_arena = TestSupport.make_arena()
		client_root.add_child(client_arena)

	## The client's own copy of its own body, once the spawn has replicated.
	## Shared rather than kept private to one suite: every test of a node that
	## exists only on the owning peer needs this same connect-spawn-poll
	## sequence. Returns null if `connect_peers()` never bound, for the same
	## reason that method returns -1 — the assertion methods live on
	## `GdUnitTestSuite`, which this class deliberately does not extend, so the
	## caller is the one that asserts.
	func spawn_client_owned_player() -> Actor:
		var port := await connect_peers()
		if port <= 0:
			return null
		var peer_id := client_api.get_unique_id()
		server_arena.floor_spawner.spawn_player(peer_id)
		await pump_until(func() -> bool: return client_arena.actor_for_peer(peer_id) != null)
		return client_arena.actor_for_peer(peer_id)

	## The host at the origin and one client-owned remote body 2000 px off, on a
	## built server floor with the turn clock on, each beside its own hostile (the
	## remote's only when `remote_hostile`) and both joined, so the host holds turn
	## 1. The floor comes first so the remote step audit is live. `{}` when the
	## peers never connected; the caller asserts and tears down.
	func spawn_two_body_fight(remote_hostile := true) -> Dictionary:
		var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0)
		doc["spawns"] = []
		doc["events"] = []
		server_arena.build_floor(doc)
		var client_remote := await spawn_client_owned_player() as PlayerActor
		if client_remote == null:
			return {}
		var server_remote := server_arena.actor_for_peer(client_remote.owner_peer_id)
		var server_host := server_arena.floor_spawner.spawn_player(1) as PlayerActor
		await pump_until(func() -> bool: return client_arena.actor_for_peer(1) != null)
		var turns := server_arena.turn_controller
		turns.enabled = true
		server_arena.run_state.embers = 0
		server_host.global_position = Vector2.ZERO
		var remote_at := Vector2(2000.0, 0.0)
		client_remote.position = remote_at
		await pump_until(
			func() -> bool:
				return (
					server_remote.global_position.distance_to(remote_at)
					< TestSupport.POSITION_EPSILON
				)
		)
		# The audit takes the jump as a warp before any hostile is near it.
		await TestSupport.advance_one_physics_frame(server_arena)
		var fights := [Vector2.ZERO, remote_at] if remote_hostile else [Vector2.ZERO]
		for at: Vector2 in fights:
			var enemy := TestSupport.add_enemy_to_arena(
				server_arena, "enemy:at-%d" % int(at.x), at + Vector2(40.0, 0.0)
			)
			enemy.process_mode = Node.PROCESS_MODE_DISABLED
		turns._begin_or_join_battle(server_host)
		turns._begin_or_join_battle(server_remote)
		return {
			"client_remote": client_remote,
			"server_remote": server_remote,
			"server_host": server_host
		}

	## Order matters: the replicated actors have to leave the tree while their
	## multiplayer API is still attached, or the interface tries to build despawn
	## packets for nodes that are already gone.
	func teardown() -> void:
		server_arena.free()
		client_arena.free()
		super()
