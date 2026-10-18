class_name ShapeCast
extends RefCounted

## Where a `shape` effect stops being a document and writes the floor (RFC 0012
## B9; D-SOURCE, D-OVERLAY and D-GAP are RFC 0012 proposals, not yet in
## ARCHITECTURE.md). A shape rides its verb: `EffectInterpreter.effective_spec`
## collects the fired skills' shapes on the resolved verb, already
## proficiency-scaled, and `VerbController` hands them here straight after the
## verb's own Event is submitted.
##
## On a success the caster writes a Euclidean disc of cells around the cell it
## stands in, nearest first, at one uniform intensity, until the run clock
## (D-CLOCK) reaches the cast tick plus the shape's duration. How much of the
## authored radius and intensity it writes is the gap (`GapCurve.gap`) between
## the attribute governing the riding verb and the floor's `resilience`: a
## neutral caster on a neutral floor writes about half, and the authored values
## are ceilings. The duration is never scaled by the gap. There is no wall filter:
## a cell over a wall is written like any other. The attribute is the caster's
## live one (`ActorAttributes.governing_effective`), so a timed `attr.*` modifier
## (RFC 0012 B6) moves the gap, the firing verb's own included.
##
## Every attempted resolution reports one `world_shaped` frame per shape, with
## `cell_count` the number of cells actually written (0 after a failed roll or a
## whiff); a hard refusal (staggered, cooldown, range) reports nothing. Clients
## take the result as one full reliable snapshot per resolution, sent once at the
## end and only when something was written, however many shapes fired.
##
## Stateless and static, like `GapCurve` and `StrikeSwing`. Draws from no seeded
## stream and reads no wall clock (D-WALL), reads no `ambient`, edits no floor
## document (D-FLOOR) and does no damage: the cells are inert until a reader
## consumes them. Called on the authority only, from inside `resolve`.


## The hand-off from `VerbController._resolve`. `shapes` is the interpreter's
## `shapes` list, `event` the verb's submitted Event and `attempted` whether the
## gate let the verb be tried (a red roll counts as an attempt, a hard refusal
## does not). A bare fixture with no arena is skipped silently. No player-only
## filter: it is inert unless a body holds ledger skills, and the oracle's run
## record reads only a player's frame.
static func after_resolution(
	actor: Actor, shapes: Array, event: Dictionary, attempted: bool
) -> void:
	if shapes.is_empty():
		return
	var arena := Arena.containing(actor)
	if arena == null:
		return
	if not attempted:
		return
	var landed := str(event.get(ContractVocabulary.EVENT_OUTCOME_FIELD, "")) == "success"
	var wrote := false
	for shape: Dictionary in shapes:
		var count := write(actor, shape) if landed else 0
		wrote = wrote or count > 0
		# The type goes verbatim: `dark` and `light` included, never neutralised.
		var payload := {
			ContractVocabulary.EVENT_ACTOR_FIELD: actor.actor_id,
			EventSink.WORLD_SHAPED_FLOOR_FIELD: Arena.floor_index_of(actor),
			ContractVocabulary.DAMAGE_TYPE_FIELD: str(shape["damage_type"]),
			EventSink.WORLD_SHAPED_CELL_COUNT_FIELD: count,
			ContractVocabulary.EVENT_TICKS_FIELD: Arena.now_tick_of(actor),
		}
		var submitted := EventSink.submit_world_shaped(payload)
		if not submitted:
			push_error("shape_cast: world_shaped frame was rejected: %s" % str(payload))
	if wrote:
		arena.floor_overlay.sync_to_all_peers()


## Writes one shape's gap-scaled disc into the caster's floor overlay and returns
## how many cells were written: the overlay's own count, after its cap and its
## replica guard. Writes only; the snapshot to clients is the caller's, once per
## resolution.
static func write(actor: Actor, shape: Dictionary) -> int:
	var arena := Arena.containing(actor)
	if arena == null or not is_instance_valid(arena.floor_overlay):
		return 0
	var attribute := ActorAttributes.governing_effective(actor, str(shape["verb"]))
	var share := GapCurve.gap(attribute, _resilience(arena.floor_state.floor_doc))
	var radius := written_value(int(shape["radius"]), share)
	var intensity := written_value(int(shape["intensity"]), share)
	var cells := disc(FloorOverlay.cell_of(actor.global_position), radius)
	var expires := Arena.now_tick_of(actor) + int(shape["duration_ticks"])
	return arena.floor_overlay.write_cells(cells, str(shape["damage_type"]), intensity, expires)


## Every lattice cell within `radius` of `center` (`dx * dx + dy * dy <= r * r`),
## nearest first, ties by x then by y, so a capped write drops the outer ring.
static func disc(center: Vector2i, radius: int) -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	for dx in range(-radius, radius + 1):
		for dy in range(-radius, radius + 1):
			if dx * dx + dy * dy <= radius * radius:
				cells.append(center + Vector2i(dx, dy))
	cells.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return _nearer(a, b, center))
	return cells


## What a caster writes of an authored value at `share`: rounded half away from
## zero and never under 1, so a cast that lands always writes something.
static func written_value(authored: int, share: float) -> int:
	return maxi(1, roundi(authored * share))


## Whether `a` sorts before `b` in `disc` order.
static func _nearer(a: Vector2i, b: Vector2i, center: Vector2i) -> bool:
	var from_a := (a - center).length_squared()
	var from_b := (b - center).length_squared()
	if from_a != from_b:
		return from_a < from_b
	if a.x != b.x:
		return a.x < b.x
	return a.y < b.y


## The floor's `resilience` when its document states a number, an explicit 0
## included; `ActorAttributes.NEUTRAL` when it states none.
static func _resilience(floor_doc: Dictionary) -> float:
	var raw: Variant = floor_doc.get(ContractFloorChecks.RESILIENCE_FIELD)
	if raw is int or raw is float:
		return float(raw)
	return ActorAttributes.NEUTRAL
