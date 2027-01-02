class_name Practice
extends RefCounted

## Local fixture hypotheses. Allocation metadata stays outside the chart.
const STARTER := "Starter"
const DEX := "Dexterity"
const STR := "Strength"
const BALANCED := "Balanced"
const UNSPENT := "Unspent"
const FLOOR_FIVE := "floor-five-1"
const PLACEMENTS := {
	STARTER: Vector3i.ZERO,
	DEX: Vector3i(20, 1, 0),
	STR: Vector3i(1, 20, 0),
	BALANCED: Vector3i(7, 7, 7),
	UNSPENT: Vector3i.ZERO
}
const SOLO := "solo-1"
const FLANK := "flank-1"
const SPLIT := "split-1"
const FORMATIONS := {
	FLANK: {"A": Vector2(-48, 0), "B": Vector2(0, -80), "C": Vector2(64, 32), "D": Vector2(112, 0)},
	SPLIT: {"A": Vector2(0, -64), "B": Vector2(-96, 32), "C": Vector2(96, 32), "D": Vector2(0, 128)}
}
const REVISION := "practice-1"
const WAVE_REVISION := "long-wave-1"
const ACTIVE_WAVE := "active-wave-2"
const APPROACH := "approach-2"
const LATE := "late-2"
const BROKEN := "route-2"
const CHARGE := "charge-3"
const WAITING := "wait-3"
const SPACED := "spaced-3"
const DUEL := "duel-3"
const GAP := "gap-3"
const SEALED := "sealed-3"
const EARLY := "crossing-early-3"
const CROSS_LATE := "crossing-late-3"
const PASSAGES := [GAP, SEALED]
const CROSSINGS := [EARLY, CROSS_LATE]
const CROSS_SEED := 3
const GUARD := Vector2(40, 40)
const GUARD_READY := 490
const CROSS_TICKS := {EARLY: 278, CROSS_LATE: 280}
const DEFENSE := {CHARGE: "Charge", SPACED: "Spaced", WAITING: "Waiting", DUEL: "Duel"}
const INTERCEPT_SEED := 3
const ROUTE_SEED := 23
const RANK := "ABCDEFGHI"
const SPACING := 34.0
const FRONT_Y := -52.0
const PITCH := PlayerActor.TURN_MOVE_STEP_PX
const STEP_TICKS := 420
const FAST_STEP_TICKS := 280
const GRUNT_TICKS := 700
const WAIT_TICKS := 280
const DIRECTIONS := {
	Vector2i.UP: "Forward", Vector2i.DOWN: "Back", Vector2i.LEFT: "Left", Vector2i.RIGHT: "Right"
}
# C1 hypotheses for the offline comparison only.
const EFFORT_REVISION := "effort-1"
const DURATION_SCALE := {"step": 0.75, "strike": 0.8}
const EXTRA_BODY := {"step": 3.0, "strike": 5.0}
const DEBT := {"step": 42, "strike": 56}
const STRAIN := 350
const BASE_RISK := 5
const RISK_INTERVAL := 35
const RISK_CAP := 50
const DEFLECTED := "deflected"
const SEED := 20270101
const HIT := "hit"
const EMPTY := "empty"
const SHORTFALL := "shortfall"
const WINDOW := 2 * TimelineClock.BASE_INTERVAL_TICKS
const PARAMS: VerbParams = preload("res://resources/defaults/verb_params.tres")
const BODY: BodyParams = preload("res://resources/defaults/body_params.tres")
const PLAYER := preload("res://scenes/player_actor.tscn")
const GRUNT := preload("res://scenes/enemy_square.tscn")
const POSITIONS := {
	"A": Vector2(-72, 0), "B": Vector2(0, -72), "C": Vector2(72, 0), "D": Vector2(0, 72)
}


static func comparison(layout: String, profile: String, revision := 1) -> Dictionary:
	var combat := layout not in [REVISION, WAVE_REVISION, SOLO]
	var state := _fixture(profile, revision, combat)
	if combat:
		_active(state, layout)
	elif layout != REVISION:
		_wave(state)
		if layout == SOLO:
			state.fixture = SOLO
			state.positions = {"A": Vector2(0, FRONT_Y)}
			state.hp = {"A": 10.0}
	var budget := 0 if profile == STARTER else 21
	var placed: Vector3i = PLACEMENTS[profile]
	return {
		"profile": profile,
		"base": "fresh" if profile == STARTER else FLOOR_FIVE,
		"budget": budget,
		"unspent": budget - placed.x - placed.y - placed.z,
		"state": state
	}


static func snapshot(specialist := false, revision := 1) -> Dictionary:
	return _fixture(DEX if specialist else STARTER, revision, false)


static func _fixture(profile: String, revision: int, combat: bool) -> Dictionary:
	var placed: Vector3i = PLACEMENTS[profile]
	var player: Actor = PLAYER.instantiate()
	var grunt: Actor = GRUNT.instantiate()
	var state := {
		"revision": revision,
		"window": 0,
		"tick": 0,
		"actor": "you",
		"fixture": REVISION,
		"incoming": false,
		"reactions": false,
		"dex": ActorAttributes.NEUTRAL + placed.x,
		"str": ActorAttributes.NEUTRAL + placed.y,
		"con": ActorAttributes.NEUTRAL + placed.z,
		"body": BODY.max_body,
		"player_extent": player.half_extent(),
		"grunt_extent": grunt.half_extent(),
		"positions": POSITIONS.duplicate(),
		"hp": {"A": 10.0, "B": 10.0, "C": 10.0, "D": 10.0},
	}
	if combat:
		state.player_hp = player.hp
		state.notice = player.perception_multiplier()
		state.grunt_notice = grunt.perception_multiplier()
	player.free()
	grunt.free()
	return state


static func wave(specialist := false, revision := 1) -> Dictionary:
	return _wave(snapshot(specialist, revision))


static func _wave(state: Dictionary) -> Dictionary:
	_rank(state)
	state.cycles = 0
	state.ordinal = 0
	_effort(state)
	return state


static func _effort(state: Dictionary) -> void:
	state.strain = 0
	state.debt = 0
	state.locked = []
	state.first_free = 0
	state.free_body = state.body


static func _rank(state: Dictionary) -> Dictionary:
	state.fixture = WAVE_REVISION
	state.player = Vector2.ZERO
	state.ready = 0
	state.carry = {}
	for i in RANK.length():
		state.positions[RANK[i]] = Vector2(SPACING * (i - 4), FRONT_Y)
		state.hp[RANK[i]] = 10.0
	return state


static func active(fixture := APPROACH, specialist := false, revision := 1) -> Dictionary:
	return _active(_fixture(DEX if specialist else STARTER, revision, true), fixture)


static func _active(state: Dictionary, fixture: String) -> Dictionary:
	if fixture == ACTIVE_WAVE:
		_rank(state)
	else:
		state.player = Vector2.ZERO
		state.ready = 0
		state.carry = {}
		state.positions.A = Vector2(-32, 0)
		state.positions.D = Vector2(96, 40)
	_effort(state)
	state.mastery = false
	state.ordinal = 0
	if fixture in DEFENSE:
		# Keep both participants standing for the return comparison.
		state.positions = {"A": Vector2(-96, 0), "C": Vector2(96, 0)}
		state.hp = {"A": 80.0, "C": 80.0}
		if fixture in [WAITING, DUEL]:
			state.positions = {"A": Vector2(-64 if fixture == DUEL else -128, 0)}
			state.hp = {"A": 80.0}
	state.sight = MovementParams.new().perception_range
	state.aggro = EnemyParams.new().aggro_range
	state.speed = 1.0
	state.obstacles = {}
	state.status = {}
	state.fixture = fixture
	state.incoming = true
	state.reactions = true
	state.seed = ROUTE_SEED if fixture == BROKEN else INTERCEPT_SEED
	if fixture in FORMATIONS:
		state.positions = FORMATIONS[fixture].duplicate()
		state.sight = 104.0
		state.aggro = 180.0
	elif fixture in PASSAGES:
		state.positions = {"A": GUARD}
		state.hp = {"A": 10.0}
		state.obstacles.wall = wall(fixture)
	elif fixture in CROSSINGS:
		state.positions = {"A": Vector2(72, 0), "B": Vector2(32, -32)}
		state.hp = {"A": 10.0, "B": 10.0}
		state.seed = CROSS_SEED
	state.strikes = 0
	state.cycles = 0
	state.impacts = 0
	state.terminal = ""
	return state


## Known layout only. Private occupancy never leaves the resolver.
static func wall(fixture: String) -> Vector2:
	return Vector2(GUARD.x, 0 if fixture == SEALED else -24)


static func enemy(state: Dictionary, id: String) -> bool:
	return id != state.actor and not (state.fixture in CROSSINGS and id == "B")


static func enemies(state: Dictionary) -> int:
	var count := 0
	for id: String in state.hp:
		if state.hp[id] > 0 and enemy(state, id):
			count += 1
	return count


static func physical(state: Dictionary) -> Dictionary:
	return {"str": state.str, "dex": state.dex, "con": state.con}


static func chart(state: Dictionary, targets: Array) -> Dictionary:
	var request := {"actor": state.actor, "window": state.window, "revision": state.revision}
	request["actions" if state.fixture != REVISION else "targets"] = targets.duplicate(true)
	return request
