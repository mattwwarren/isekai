class_name ClashSupport
extends RefCounted

## Shared fixtures for the clash suites (RFC 0020): `test_clash.gd`,
## `test_clash_contract.gd`, `test_clash_reactions.gd`, `test_clash_ladder.gd`,
## `test_clash_screen.gd` and `test_clash_stamp.gd`. Not a suite: it sits on the
## non-suite exclusion list in `scripts/game-tests.sh`. Static, taking the calling
## suite wherever it asserts or frees, as `StatusSupport` does.
##
## The draw is never stubbed: a case that needs one reaction searches run seeds for
## a stream that draws it, the way `TestSupport.pin_failed_red_roll` pins a red roll.

const SEED_LIMIT := 5000
const REACTION_EVENT_VERBS := ["dodge", "block", "parry"]
const ROOMY_HP := 1.0e6


## A fresh arena and fight, `{arena, player, enemy}`, freeing `previous`. The Warden
## has the highest odds, so a seed for any reaction is found at once. `previous` is
## untyped because the suite's `auto_free` has already freed it by the next case, and
## a typed argument refuses a freed object.
static func stand_up(suite: GdUnitTestSuite, previous: Variant, clash_enabled: bool) -> Dictionary:
	if is_instance_valid(previous):
		previous.free()
	EventSink.clear()
	var arena: Arena = suite.auto_free(TestSupport.make_arena())
	suite.add_child(arena)
	arena.clash_enabled = clash_enabled
	var bodies := TestSupport.make_combat_arena(arena)
	var enemy: EnemySquare = bodies["enemy"]
	enemy.archetype = "the-warden"
	for body: Actor in [bodies["player"], enemy]:
		body.hp_max = ROOMY_HP
		body.hp = ROOMY_HP
	return {"arena": arena, "player": bodies["player"], "enemy": enemy}


## The stream `striker`'s next blow on `target` draws its reaction from.
static func stream(striker: Actor, target: Actor) -> RandomNumberGenerator:
	return striker.verb_controller.resolution_rng("clash", target.actor_id)


## Sets the first run seed whose next draw for `target` is `wanted`. False when
## none in range is, which a caller asserts on. Called right before the strike: the
## stream is keyed on the striker's Event sequence.
static func seed_for(arena: Arena, striker: Actor, target: Actor, wanted: String) -> bool:
	var archetype := (target as EnemySquare).archetype if target is EnemySquare else ""
	var odds := Clash.chances(archetype, target, striker)
	for candidate: int in range(1, SEED_LIMIT):
		arena.run_state.run_seed = candidate
		if Clash.draw(odds, stream(striker, target)) == wanted:
			return true
	return false


static func strike(striker: Actor, target: Actor) -> Dictionary:
	return striker.verb_controller.resolve(
		"strike", {"target": target, "shape": Attack.SHAPE_SWEEP}
	)


## The reactions `actor` reported.
static func reaction_events(actor: Actor) -> Array:
	return EventSink.events().filter(
		func(event: Dictionary) -> bool:
			return event["actor"] == actor.actor_id and event["verb"] in REACTION_EVENT_VERBS
	)


## Asks for a reaction and asserts that none was drawn, paid for or reported.
static func assert_no_reaction(suite: GdUnitTestSuite, striker: Actor, target: Actor) -> void:
	var before := target.body_component.current
	var mark := target.reacted_at_turn
	suite.assert_str(Clash.react(striker, target)).is_equal(Clash.NONE)
	suite.assert_array(reaction_events(target)).is_empty()
	suite.assert_float(target.body_component.current).is_equal(before)
	suite.assert_int(target.reacted_at_turn).is_equal(mark)


static func set_target(target: Actor, dex: float, con: float, strength: float) -> void:
	target.attributes = {"dex": dex, "con": con, "str": strength}


static func set_striker(striker: Actor, dex: float, strength: float) -> void:
	striker.attributes = {"dex": dex, "str": strength}
