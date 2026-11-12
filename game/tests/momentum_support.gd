class_name MomentumSupport
extends RefCounted

## Setup the verb-momentum suites (RFC 0015 B4, D-MOMENTUM) share: the loopback
## join, the strike reader, the per-press pool delta and the scripted-decision
## runner. Not a test suite itself; `scripts/game-tests.sh` excludes it. Lives
## apart from `TestSupport` so that file does not regrow toward gdlint's
## `max-file-lines`, the same reason `RefundSupport` does.

## An hp no run of test strikes at power 12 can take to zero.
const TOUGH_HP := 10000.0


## Connects the loopback, spawns the client peer's player on the server and waits
## for its mirror on the client. Returns [server_actor, client_actor]; both are
## null when the peers failed to connect, so the caller asserts on them.
static func join(net: NetLoopback) -> Array:
	var port := await net.connect_peers()
	if port <= 0:
		return [null, null]
	var peer_id := net.client_api.get_unique_id()
	net.server_arena.floor_spawner.spawn_player(peer_id)
	await net.pump_until(func() -> bool: return net.client_arena.actor_for_peer(peer_id) != null)
	return [net.server_arena.actor_for_peer(peer_id), net.client_arena.actor_for_peer(peer_id)]


## The strikes in the sink so far, in order.
static func strike_events() -> Array:
	var strikes: Array = []
	for event: Dictionary in EventSink.events():
		if str(event.get(ContractVocabulary.EVENT_VERB_FIELD, "")) == VerbParams.STRIKE:
			strikes.append(event)
	return strikes


## The verb's cost after its D-VERBMOD offset, before any momentum discount.
static func cost(actor: Actor, verb: String) -> float:
	return actor.verb_controller.modified_spec(verb).cost


## Resolves one press and reports what it took: the Event and each pool's current
## before minus after.
static func press(actor: Actor, verb: String, aim: Dictionary) -> Dictionary:
	var body_before := actor.body_component.current
	var mana_before := actor.mana_component.current
	var event := actor.verb_controller.resolve(verb, aim)
	return {
		"event": event,
		"body_delta": body_before - actor.body_component.current,
		"mana_delta": mana_before - actor.mana_component.current,
	}


## Runs `steps` in order: each is a `{"verb", "aim"}` decision or a `{"hit": amount}`
## that lands `amount` of HP damage on `actor`. One `{"verb", "outcome", "streak",
## "body"}` row per decision, read from its Event; `body` is the pool after it.
static func run_script(actor: Actor, steps: Array) -> Array:
	var rows: Array = []
	for step: Dictionary in steps:
		if step.has("hit"):
			actor.take_damage(float(step["hit"]), "enemy:script")
			continue
		var event := actor.verb_controller.resolve(str(step["verb"]), step.get("aim", {}))
		var ctx: Dictionary = event.get(ContractVocabulary.EVENT_CTX_FIELD, {})
		var row := {
			"verb": str(step["verb"]),
			"outcome": str(event.get(ContractVocabulary.EVENT_OUTCOME_FIELD, "")),
			"streak": ctx.get(ContractConditionChecks.EVENT_CTX_STREAK_FIELD, -1),
			"body": actor.body_component.current,
		}
		rows.append(row)
	return rows


## Gives `enemy` an hp no run of test strikes can take to zero, so it stays
## targetable and a strike into it stays a `success`.
static func toughen(enemy: EnemySquare) -> void:
	enemy.hp_max = TOUGH_HP
	enemy.hp = TOUGH_HP
