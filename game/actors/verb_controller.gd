class_name VerbController
extends Node

## D-AUTH: every verb resolves here, on the multiplayer authority, and every
## resolution emits a contract Event — including a refused one. A verb that
## fails silently is a hole in the record the oracle mines for motifs.

const HISTORY_LEN := 3
const TARGETED_VERBS := ["strike", "observe", "persuade", "intimidate", "deceive", "soothe"]
## Block is the exhausted player's last answer, so it is not gated on the pool
## it still drains. This is about the *gate* only — see DRAINED_WHILE_HELD for
## the separate question of how the cost is taken.
const STAMINA_EXEMPT := ["block"]
## Verbs whose cost column is a rate, not a charge: block at 6/s and sprint at
## 4/s. `_physics_process` takes their cost per second for as long as the stance
## is held, so `_apply` must not also charge them flat on the press. Kept apart
## from STAMINA_EXEMPT because the two lists answer different questions —
## sprint is drained *and* gated, block is drained and ungated.
const DRAINED_WHILE_HELD := ["block", "sprint"]
const DEFAULT_PERCEPTION_RANGE := 320.0

@export var verb_params: VerbParams = preload("res://resources/defaults/verb_params.tres")

var last_verb_at_ms := 0

var _history: Array = [null, null, null]
var _sequence := 0

@onready var _actor := get_parent() as Actor


func _ready() -> void:
	verb_params = verb_params.duplicate(true)


## Where a held stance's cost is actually taken: block and sprint drain per
## second for as long as they are held, instead of the flat charge `_apply()`
## takes for every other verb (see the DRAINED_WHILE_HELD skip there). Regen
## ticks here too, not in StaminaComponent's own `_physics_process` — the
## component's `current` replicates from the server (D-AUTH), and this is the
## only node whose authority actually matches that: the actor body's own
## authority belongs to the owning peer, but VerbController's is pinned to the
## server regardless of who owns the body.
func _physics_process(delta: float) -> void:
	if not is_multiplayer_authority():
		return
	_actor.stamina_component.tick(delta)
	if _actor.blocking:
		_actor.stamina_component.spend(verb_params.block.cost * delta)
	if _actor.movement_component == null:
		return
	if _actor.movement_component.mode == MovementComponent.Mode.SPRINT:
		_actor.stamina_component.spend(verb_params.sprint.cost * delta)
		# Gating the press is not enough on its own: a sprint that started on a
		# full bar would otherwise keep running for free once the bar emptied
		# under it. Same reversion `release_stance("sprint")` performs.
		if _actor.stamina_component.current <= 0.0:
			_actor.movement_component.mode = MovementComponent.Mode.WALK


## The only entry point a peer can reach. `call_local` so the listen server's
## own player takes the same path as a remote one.
@rpc("any_peer", "call_local", "reliable")
func request_verb(verb: String, aim: Dictionary) -> void:
	if not is_multiplayer_authority():
		return
	resolve(verb, aim)


## Block's release edge: not a verb of its own (D-VERBS keeps the set at
## thirteen), just the state a held block reverts to when the button lifts.
@rpc("any_peer", "call_local", "reliable")
func release_block() -> void:
	if not is_multiplayer_authority():
		return
	_actor.blocking = false
	_actor.block_press_time_ms = -1


## Sprint/sneak/crouch's release edge — same reasoning as release_block: the
## verb itself entered the stance, this is only its reversion.
@rpc("any_peer", "call_local", "reliable")
func release_stance(verb: String) -> void:
	if not is_multiplayer_authority():
		return
	match verb:
		"sprint", "sneak":
			_actor.movement_component.mode = MovementComponent.Mode.WALK
		"crouch":
			_actor.height_layer = HeightLayer.GROUND


## Returns the emitted Event so a caller can assert on it; the Event has
## already been handed to the sink by the time this returns.
func resolve(verb: String, aim: Dictionary) -> Dictionary:
	var spec := verb_params.get_spec(verb)
	if spec == null:
		push_error("verb: %s is outside the fixed thirteen" % verb)
		return {}
	var target := _target_for(verb, aim)
	var ctx := build_ctx(target)
	var outcome := _gate(verb, spec, target)
	if outcome == "success":
		outcome = _apply(verb, spec, target, aim)
	var event := _event(verb, outcome, target, ctx)
	EventSink.submit(event)
	_record(verb)
	return event


## A parry is not requested, it is what a well-timed block turns into when an
## attack resolves against it — so the defender's Event is minted here rather
## than through `resolve`. A defender who cannot afford the cost does not get
## the conversion at all: the caller should fall through to an ordinary block
## or hit instead of calling this.
func resolve_parry(attacker: Actor) -> Dictionary:
	var spec := verb_params.parry
	if not can_afford_parry():
		return {}
	# Net-zero, not free: `can_afford_parry` already guarantees the pool covers
	# the cost, so `spend` never clamps and the refund undoes it exactly. The
	# round trip is what restarts the regen delay — a parry is still a verb the
	# player paid attention for, so it should not leave the pool regenerating as
	# though nothing happened.
	_actor.stamina_component.spend(spec.cost)
	_actor.stamina_component.refund(spec.cost)
	var event := _event("parry", "success", attacker, build_ctx(attacker))
	EventSink.submit(event)
	_record("parry")
	return event


func can_afford_parry() -> bool:
	return _actor.stamina_component.can_spend(verb_params.parry.cost)


func parry_window_ms() -> int:
	return verb_params.parry.window_ms


## True when this actor's block was pressed recently enough to convert.
func is_parrying() -> bool:
	if not _actor.is_blocking() or _actor.block_press_time_ms < 0:
		return false
	return Time.get_ticks_msec() - _actor.block_press_time_ms <= parry_window_ms()


func cooldown_remaining_ms(verb: String) -> int:
	return maxi(0, int(_actor.cooldowns.get(verb, 0)) - Time.get_ticks_msec())


## Snapshot of the state that made the verb hard or easy, taken before the cost
## is paid — the contract's ctx describes the moment of the attempt.
func build_ctx(target: Actor) -> Dictionary:
	return {
		"hp_pct": _actor.hp_percent(),
		"stamina_pct": _actor.stamina_component.percent(),
		"target_kind": "none" if target == null else target.disposition_kind(),
		"target_will_pct": null if target == null else target.will_percent(),
		"distance":
		0.0 if target == null else _actor.global_position.distance_to(target.global_position),
		"enemies_in_range": _hostiles_in_range(),
		"ms_since_last_verb": _gap_ms(),
		"last_verbs": _history.duplicate(),
		"telegraph_tier": _incoming_telegraph_tier(),
		"floor": _floor_index(),
	}


## An RPC cannot carry an object reference, so a remote client names its target
## by path and the authority resolves it here rather than trusting a reference
## the client built.
func _target_for(verb: String, aim: Dictionary) -> Actor:
	if not verb in TARGETED_VERBS:
		return null
	if aim.has("target"):
		return aim["target"] as Actor
	var path: NodePath = aim.get("target_path", NodePath())
	if path.is_empty():
		return null
	return _actor.get_node_or_null(path) as Actor


func _gate(verb: String, spec: VerbSpec, target: Actor) -> String:
	if _actor.is_staggered():
		return "fail"
	if cooldown_remaining_ms(verb) > 0:
		return "fail"
	if not verb in STAMINA_EXEMPT and not _can_start(verb, spec):
		return "fail"
	if verb in TARGETED_VERBS and not _in_range(spec, target):
		return "fail"
	return "success"


## A flat-cost verb needs its whole cost sitting in the pool. A drained stance's
## cost is a rate, so comparing the pool against it would be a category error —
## what disqualifies sprint is an empty bar, not a bar shorter than one second
## of running.
func _can_start(verb: String, spec: VerbSpec) -> bool:
	if verb in DRAINED_WHILE_HELD:
		return _actor.stamina_component.current > 0.0
	return _actor.stamina_component.can_spend(spec.cost)


func _in_range(spec: VerbSpec, target: Actor) -> bool:
	if target == null:
		return false
	return _actor.global_position.distance_to(target.global_position) <= spec.range


## One exit so the branch table stays readable; social verbs and observe pay
## their cost, emit, and change nothing until B2. Block and sprint are exempt
## from the flat charge: their cost drains per second while the stance is held
## (see `_physics_process`) rather than being spent on press.
func _apply(verb: String, spec: VerbSpec, target: Actor, aim: Dictionary) -> String:
	if not verb in DRAINED_WHILE_HELD:
		_actor.stamina_component.spend(spec.cost)
	_actor.cooldowns[verb] = Time.get_ticks_msec() + spec.cooldown_ms
	var outcome := "success"
	match verb:
		"dodge":
			_actor.open_iframes(spec.window_ms)
		"strike":
			outcome = _swing(spec, target, str(aim.get("shape", "")))
		"block":
			_actor.blocking = true
			_actor.block_press_time_ms = Time.get_ticks_msec()
		"sprint":
			_actor.movement_component.mode = MovementComponent.Mode.SPRINT
		"sneak":
			_actor.movement_component.mode = MovementComponent.Mode.SNEAK
		"jump":
			_actor.height_layer = HeightLayer.AIRBORNE
		"crouch":
			_actor.height_layer = HeightLayer.CROUCHED
	return outcome


## Resolution order is i-frames, then height, then the defender's guard: a dodge
## beats anything, a read of the tell beats the shape, and a block only ever
## softens what already reached you.
func _swing(spec: VerbSpec, target: Actor, shape: String) -> String:
	if target == null:
		return "fail"
	var attack := Attack.from_shape(shape, spec.power)
	if target.is_iframe_active():
		return "fail"
	if not attack.lands_on(target.height_layer):
		return "fail"
	var guard: VerbController = target.verb_controller
	if guard != null and guard.is_parrying() and guard.can_afford_parry():
		guard.resolve_parry(_actor)
		_actor.stagger(guard.verb_params.parry_stagger_ms)
		return "fail"
	var multiplier := 1.0
	if target.is_blocking() and guard != null:
		multiplier = guard.verb_params.block.power
	target.take_damage(attack.power * multiplier)
	return "success"


func _event(verb: String, outcome: String, target: Actor, ctx: Dictionary) -> Dictionary:
	_sequence += 1
	return {
		"id": "%s|%s|%d|%d" % [_actor.actor_id, verb, Time.get_ticks_msec(), _sequence],
		"t_ms": Time.get_ticks_msec(),
		"actor": _actor.actor_id,
		"verb": verb,
		"outcome": outcome,
		"target": null if target == null else target.actor_id,
		"observers": _observers(),
		"ctx": ctx,
	}


func _record(verb: String) -> void:
	_history.push_front(verb)
	_history.resize(HISTORY_LEN)
	last_verb_at_ms = Time.get_ticks_msec()


func _gap_ms() -> int:
	if last_verb_at_ms == 0:
		return 0
	return maxi(0, Time.get_ticks_msec() - last_verb_at_ms)


## Reach for spotting `observed`: sneak and crouch are the observed actor's own
## multipliers on how far *others* can perceive it, so they apply here rather
## than to this actor's own base range.
func _perception_range(observed: Actor = null) -> float:
	if _actor.movement_component == null:
		return DEFAULT_PERCEPTION_RANGE
	var reach := _actor.movement_component.movement_params.perception_range
	if observed != null:
		reach *= observed.perception_multiplier()
	return reach


func _hostiles_in_range() -> int:
	var count := 0
	for peer in _actor.peers():
		var other: Actor = peer
		if (
			other.disposition_kind() == "hostile"
			and (
				_actor.global_position.distance_to(other.global_position)
				<= _perception_range(other)
			)
		):
			count += 1
	return count


func _observers() -> Array:
	var seen: Array = []
	for peer in _actor.peers():
		var other: Actor = peer
		if _actor.global_position.distance_to(other.global_position) <= _perception_range(other):
			seen.append(other.actor_id)
	return seen


func _incoming_telegraph_tier() -> int:
	for peer in _actor.peers():
		if peer is EnemySquare and (peer as EnemySquare).is_telegraphing_at(_actor):
			return (peer as EnemySquare).current_tier
	return 0


## B3 wires real floors; until then every Event reports the ground floor.
func _floor_index() -> int:
	var node := _actor.get_parent()
	while node != null:
		if node is Arena:
			return (node as Arena).floor_index
		node = node.get_parent()
	return 0
