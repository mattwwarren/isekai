class_name MomentumSupport
extends RefCounted

const EVENT_CTX_RED_FIELD := "red"

## Setup the verb-momentum suites (RFC 0015 B4, D-MOMENTUM) share: the per-press
## pool delta and the scripted-decision runner. Not a test suite itself;
## `scripts/game-tests.sh` excludes it. Lives
## apart from `TestSupport` so that file does not regrow toward gdlint's
## `max-file-lines`, the same reason `RefundSupport` does.

## An hp no run of test strikes at power 12 can take to zero.
const TOUGH_HP := 10000.0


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


## An opponent beside `actor` in `arena`, toughened so a run of strikes into it stays
## a `success`. Takes the calling suite for `auto_free`, as `TestSupport.assert_color`
## takes it for its assertions. Promoted from `test_networking_momentum.gd`.
static func opponent_beside(suite: GdUnitTestSuite, arena: Arena, actor: Actor) -> EnemySquare:
	var opponent: EnemySquare = TestSupport.make_combat_arena(arena, actor)["enemy"]
	suite.auto_free(opponent)
	toughen(opponent)
	return opponent


## Fails `suite` when any property `synchronizer` on `body` replicates has a path
## containing one of `banned`. Promoted from `test_verb_momentum_authority.gd`;
## `scene` names the scene in the failure message.
static func assert_not_replicated(
	suite: GdUnitTestSuite, body: Actor, synchronizer: String, scene: String, banned: Array
) -> void:
	var config := (body.get_node(synchronizer) as MultiplayerSynchronizer).replication_config
	suite.assert_int(config.get_properties().size()).is_greater(0)
	for path: NodePath in config.get_properties():
		for word: String in banned:
			(
				suite
				. assert_bool(str(path).contains(word))
				. override_failure_message("%s replicates %s" % [scene, path])
				. is_false()
			)
