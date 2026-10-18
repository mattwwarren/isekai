class_name WorldReader
extends RefCounted

## The `world` mapping a skill's `when` reads (RFC 0012 B10; D-OVERLAY, D-READ
## and D-TYPE are RFC 0012 proposals, not yet in ARCHITECTURE.md): the thin join
## between the floor overlay under a body (`FloorOverlay`, B8) and the evaluator
## that takes a world (`MotifMatcher.evaluate_condition`, B7). One static read,
## so the authority, a peer and the suites build the mapping the same way.
##
## Keys, each present only when there is a datum, since an absent key is what
## the evaluator reads as a silent false under every op:
## - `terrain`: the type of the live cell, or of the floor's `ambient`, under the
##   body. Neutralised like a strike's type (`Attack.engine_type`), so `dark`,
##   `light` and anything outside the contract's set read as no terrain.
## - `last_damage_type`: the `damage_type` of the body's own previous verb Event,
##   which its caller holds (`VerbController`). Never damage taken: a hazard hit
##   emits no Event.
##
## `opponents_in_reach` is deliberately never populated. "Reach" is undefined for
## it (perception range is not a verb's reach, and the skills that read it fold
## that reach themselves), and defining it would set a D-READ semantic the
## oracle's pricing treats as unmodelled. A `when` on it is false by design.
##
## Stateless and static; it never errors, draws from no seeded stream and reads no
## wall clock (D-WALL). On a peer it reads the replicated overlay and run clock,
## so it answers as the authority does.

const TERRAIN_FIELD := "terrain"
const LAST_DAMAGE_TYPE_FIELD := "last_damage_type"


## `{}` or `{terrain, last_damage_type}` for `actor`, each key only when it has a
## value. `last_damage_type` is passed in, "" for none.
static func read(actor: Actor, last_damage_type := "") -> Dictionary:
	var world := {}
	var terrain := terrain_under(actor)
	if not terrain.is_empty():
		world[TERRAIN_FIELD] = terrain
	if not last_damage_type.is_empty():
		world[LAST_DAMAGE_TYPE_FIELD] = last_damage_type
	return world


## The engine type standing under `actor`, or "" for no datum: no body, no arena
## (every bare fixture), no overlay node, no live cell and no baseline, or a type
## the engine does not act on.
static func terrain_under(actor: Actor) -> String:
	if actor == null or not is_instance_valid(actor):
		return ""
	var arena := Arena.containing(actor)
	if arena == null or not is_instance_valid(arena.floor_overlay):
		return ""
	var raw: Variant = arena.floor_overlay.terrain_at(actor.global_position)
	if raw == null:
		return ""
	return Attack.engine_type(str(raw))
