class_name HazardTick
extends RefCounted

## Typed hazards (RFC 0012 B10; D-OVERLAY, D-TYPE and D-GAP are in
## ARCHITECTURE.md). Once per beat, every targetable body
## standing on a hazardous cell of the floor overlay takes damage of that cell's
## type. A beat is one turn-consuming decision (D-TURN, D-CLOCK), so the one call
## is `Arena.on_turn_consumed`, after the run clock has advanced: a cell expiring
## on that tick no longer applies. With several players in a fight each player's
## decision is a beat, so co-op multiplies hazard damage.
##
## The hazardous types are the ones the engine acts on (`Attack.engine_type`):
## heat, chill and shock. `dark` and `light` deal nothing, as a strike of either
## is untyped. A hazard is a standing condition, not a blow: i-frames, height,
## parry and block answer an attacker (D-WINDOW) and do not apply; resistance
## does. It reads no body attribute and not the floor's `resilience`, which
## already bounded a shaped cell when it was written (B9).
##
## A landed typed tick also attaches the type's rider through `StrikeSwing.deal`
## (RFC 0014 B2; the D-RIDER* ids are RFC 0014 proposals, not yet in
## ARCHITECTURE.md). Its strength is the intensity figure the damage already used
## (`strength_for`), a standing cell refreshes the rider each beat, and it still
## reads no attribute the damage did not already read. A shock cell's rider is a
## delay (RFC 0014 B3): it pushes a standing hostile's `next_at` each beat, under
## `BlowRider`'s cap.
##
## Everything a hazard owns lives here, each in one named place: the magnitude,
## the attribution and the persona floor. Authority only (D-AUTH). Stateless and
## static, like `ShapeCast` and `StrikeSwing`; emits no Event, draws from no
## seeded stream and reads no wall clock (D-WALL).

## Damage at a cell whose intensity equals a neutral attribute, before the gap:
## about 1.2 HP at intensity 1, 5.0 at 50 and 8.8 at 100. A tuning constant and a
## proposal (RFC 0012 B10), like `GapCurve.GAP_SCALE`, not a contract number.
const HAZARD_BASE_DAMAGE := 10.0
## The HP a persona-backed body is never taken below by a hazard. A persona's
## death sends a death frame and enqueues a persisted oracle replacement, neither
## reversible, and a floor-wide `ambient` reaches every body every beat, so the
## environment alone never kills one. A deliberate limit awaiting the operator's
## decision; anonymous bodies and players are not floored.
const PERSONA_FLOOR_HP := 1.0
## A hazard's attribution is `hazard:<type>`: never empty, so a downed or death
## frame naming it passes `ContractLinkChecks`, and never an actor id, so it
## resolves to no body. The kill pays the run-wide defeat XP like any other and
## heals nobody, since no `PlayerActor` landed it.
const KILLER_PREFIX := "hazard:"


## The killer id a hazard of `type` is attributed under, e.g. `hazard:heat`.
static func source_id(type: String) -> String:
	return KILLER_PREFIX + type


## Whether `killer_id` names a hazard rather than a body.
static func is_source(killer_id: String) -> bool:
	return killer_id.begins_with(KILLER_PREFIX)


## One tick's damage at a cell of `type` and `intensity` to a body with `resist`:
## the base times the gap of the intensity over a neutral attribute, times one
## minus the body's resistance to the type (the strike's own figure). No rounding.
static func damage_for(intensity: int, resist: Dictionary, type: String) -> float:
	var share := GapCurve.gap(float(intensity), ActorAttributes.NEUTRAL)
	return HAZARD_BASE_DAMAGE * share * (1.0 - Attack.resist_for(type, resist))


## The multiplier part of `damage_for`: the gap of the intensity over a neutral
## attribute, times one minus the body's resistance to the type. The strength of
## the rider a tick attaches (D-RIDERSCALE). No factor 2, unlike a strike's:
## exactly 0.5 at intensity 50, about 0.12 to 1.76 over the contract's range.
static func strength_for(intensity: int, resist: Dictionary, type: String) -> float:
	var share := GapCurve.gap(float(intensity), ActorAttributes.NEUTRAL)
	return share * (1.0 - Attack.resist_for(type, resist))


## One beat's hazard for every body in `arena`. Operator note 1 (#703): this does
## not run where an ordinary lethal blow does, since a hostile's blow downs a
## player inside `TurnBasedCombat._consume_turn` (turn_based_combat.gd:464) before
## `_rotate_queue_after_turn` drops it (:465, :494-498) and a player's strike
## kills inside `VerbController._apply` (verb_controller.gd:333) before
## `player_action_resolved` (:354), while this runs after the rotation, from
## `on_turn_consumed` (verb_controller.gd:358, turn_based_combat.gd:638); so a
## hazard-killed hostile is left exactly as a strike-killed telegraphing one,
## skipped by `_prepare_attacks` (:799) and `_resolve_pending_attacks` (:823), and
## a hazard-downed player keeps the queue front until the authority's next
## `_physics_process` sweep (:99-104) drops it through `_remove_queue_slot`
## (:423-438), which cancels its tells or ends the fight.
static func after_beat(arena: Arena) -> void:
	if arena == null or not arena.is_multiplayer_authority():
		return
	if not is_instance_valid(arena.floor_overlay):
		return
	for child: Node in arena.actors.get_children().duplicate():
		if not is_instance_valid(child) or not child is Actor:
			continue
		var body := child as Actor
		if body.is_targetable():
			_tick(arena.floor_overlay, body)


## The cell under `body`, read once, applied once.
static func _tick(overlay: FloorOverlay, body: Actor) -> void:
	var cell := overlay.cell_at(body.global_position)
	var type := Attack.engine_type(str(cell.get(FloorOverlay.TYPE_KEY, "")))
	if type.is_empty():
		return
	var intensity := int(cell.get(FloorOverlay.INTENSITY_KEY, 0))
	var strength := strength_for(intensity, body.resist, type)
	if strength > 0.0:
		# The guard is on the strength, not the damage: a floored persona takes none
		# (`damage` 0.0, which `deal` leaves inert) and still holds a fresh rider.
		var damage := _floored(body, damage_for(intensity, body.resist, type))
		# A hazard is not a verb, but a death frame needs one: "" lets `KillingBlow`
		# supply its default, and the `hazard:` killer id tells the cases apart.
		StrikeSwing.deal(body, damage, source_id(type), "", type, strength)


## `damage`, cut so a persona-backed body ends at `PERSONA_FLOOR_HP` at the
## lowest. Applied after resistance; never negative, so it never raises hp.
static func _floored(body: Actor, damage: float) -> float:
	if body.persona_id.is_empty():
		return damage
	return minf(damage, maxf(0.0, body.hp - PERSONA_FLOOR_HP))
