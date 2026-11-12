class_name RefundSupport
extends RefCounted

## Setup the defeat-refund suites (RFC 0015 B2) and the death/refresh heal suite
## share: a floor document carrying `pool_on_defeat`, a player placed off the
## entry-room checkpoint, a credited kill, and a drained pair of pools.
## Not a test suite itself; `scripts/game-tests.sh` excludes it. Lives apart
## from `TestSupport` so that file does not regrow toward gdlint's
## `max-file-lines`.


## The bundled floor-0 document with its spawns cleared, so no hostile wanders in
## to muddy a kill. Same move as `test_turn_idle_bound.gd`, which builds bundled
## floor 0 with spawns cleared.
static func bundled_floor_doc(index := 0) -> Dictionary:
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % index)
	doc["spawns"] = []
	return doc


## A bundled-floor-0 document with `heal_on_kill` set to `heal_on_kill` and
## `pool_on_defeat` set to `shares` (a Dictionary), or erased when `shares` is
## null, so the reader sees no field at all.
static func floor_doc(shares: Variant, heal_on_kill := 1.0) -> Dictionary:
	var doc := bundled_floor_doc(0)
	doc["heal_on_kill"] = heal_on_kill
	if shares == null:
		doc.erase(ContractFloorChecks.POOL_ON_DEFEAT_FIELD)
	else:
		doc[ContractFloorChecks.POOL_ON_DEFEAT_FIELD] = shares
	return doc


## Builds `doc` on the arena and adds a player `player:<tag>` to it. The player
## is moved off the entry-room centre BEFORE entering the tree: on floor zero that
## room is the hub, so a body that overlaps the checkpoint trigger even for the
## frame it is added meditates (D-MEDITATE) and comes back to full, hiding the
## refund or the heal. The trigger reads the position the body arrived at. The
## offset is required for any floor doc whose `checkpoint` is the entry room (the
## heal tests' `"checkpoint": "room:0"`); bundled `floor_0.json` names `room:2`,
## so the offset is belt-and-braces there, and a drained pool that reads full
## after the kill means a meditation fired.
static func stand_player(
	suite: GdUnitTestSuite, arena: Arena, doc: Dictionary, tag := "refund"
) -> PlayerActor:
	arena.build_floor(doc)
	var player: PlayerActor = suite.auto_free(TestSupport.make_player("player:%s" % tag))
	player.position = arena.floor_state.entry_room_center() + Vector2(Arena.TILE_PX * 3.0, 0.0)
	arena.actors.add_child(player, true)
	return player


## The credited kill: a hostile `enemy:<tag>` takes a lethal blow from `player`,
## then one process frame runs the real `GameOverFlow.handle_death` and the
## `queue_free` it queues. Hoisted from `test_death_and_refresh.gd`'s
## `_hp_after_a_credited_kill`.
static func credited_kill(
	suite: GdUnitTestSuite, arena: Arena, player: PlayerActor, tag := "refund"
) -> void:
	var enemy: EnemySquare = suite.auto_free(TestSupport.make_enemy("enemy:%s" % tag))
	arena.actors.add_child(enemy, true)
	enemy.take_damage(enemy.hp_max * 2.0, player.actor_id)
	await suite.get_tree().process_frame


static func drain_pools(player: PlayerActor) -> void:
	player.mana_component.current = 0.0
	player.body_component.current = 0.0
