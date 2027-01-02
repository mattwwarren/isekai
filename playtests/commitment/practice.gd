class_name Practice
extends RefCounted

## Local fixture hypotheses. All arrangements use the same two profiles.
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


static func snapshot(specialist := false, revision := 1) -> Dictionary:
	return _fixture(specialist, revision, false)


static func _fixture(specialist: bool, revision: int, combat: bool) -> Dictionary:
	var player: Actor = PLAYER.instantiate()
	var grunt: Actor = GRUNT.instantiate()
	var state := {
		"revision": revision,
		"window": 0,
		"tick": 0,
		"actor": "you",
		"seed": SEED,
		"fixture": REVISION,
		"incoming": false,
		"reactions": false,
		"dex": ActorAttributes.NEUTRAL + (20.0 if specialist else 0.0),
		"str": ActorAttributes.NEUTRAL + (1.0 if specialist else 0.0),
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
	return _rank(snapshot(specialist, revision))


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
	var state := _fixture(specialist, revision, true)
	if fixture == ACTIVE_WAVE:
		_rank(state)
	else:
		state.player = Vector2.ZERO
		state.ready = 0
		state.carry = {}
		state.positions.A = Vector2(-32, 0)
		state.positions.D = Vector2(96, 40)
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
	state.strikes = 0
	state.cycles = 0
	state.impacts = 0
	state.terminal = ""
	return state


static func chart(state: Dictionary, targets: Array) -> Dictionary:
	var request := {"actor": state.actor, "window": state.window, "revision": state.revision}
	request["actions" if state.fixture != REVISION else "targets"] = targets.duplicate(true)
	return request
