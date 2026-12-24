class_name StrikeSwing
extends RefCounted

## One strike, resolved on the authority: whether the blow reached its target,
## what it cost the target, and the breadcrumbs the strike leaves on both bodies.
## Stateless and static, like `GapCurve` and `RedRoll`. Moved out of
## `VerbController` (#700), which sat at gdlint's `max-file-lines` ceiling;
## `VerbController._apply` calls `resolve` for its strike branch and
## `VerbController._resolve` calls `stamp` on the strike's Event.
##
## Typed strikes (RFC 0012 B4, D-TYPE in ARCHITECTURE.md):
## a landed blow's HP damage is multiplied by 1 minus the
## target's resistance to the strike's type. `damage_type` here is always the
## engine type (`Attack.engine_type`), so a disabled type arrives as "" and the
## strike is untyped.
##
## Opposition (RFC 0013 B1, D-OPPOSE, an RFC 0013 proposal not yet in
## ARCHITECTURE.md): a landed blow's HP damage is also multiplied by
## `2 * gap(attacker str, target con)`, the pair coming from the contract's
## opposition table. Equal attributes make the factor exactly 1.0, and a body
## that holds none reads neutral on both sides, so such a strike deals what it
## dealt before. Hazards and every other caller of `deal` never reach it.
##
## Riders (RFC 0014 B1, the D-RIDER* proposals, not yet in ARCHITECTURE.md): a
## landed typed blow also attaches a timed attribute modifier to its target
## (`BlowRider`), sized by the blow's final multiplier. `resolve` and
## `HazardTick._tick` pass a strength; only the default attaches nothing.


## Resolution order is i-frames, then height, then a driven body's drawn reaction
## (`Clash.react`, RFC 0020 B1), then the defender's guard: a dodge beats
## anything, a read of the tell beats the shape, and a block only ever softens
## what already reached you. I-frames, a missed height, a drawn dodge or counter
## and a parry are each a `fail` before any damage or resistance is read, so a
## weakness never defeats a dodge and a resistance never rescues one. A body that
## reacted does not also parry. On a blow that lands: the folded power, times the
## block column if the target is blocking or drew a block, times
## `2 * gap(str, con)` (D-OPPOSE), times `1 - resist` if typed.
##
## No rounding: `deal` hands the float to `take_damage` as it is. Damage taken
## adds no exhaustion (D-EXHAUST): only a failed red roll does.
## The same three factors, times nothing else, are the strength of the rider a
## typed blow leaves on its target (`BlowRider`, RFC 0014 B1).
static func resolve(
	attacker: Actor, spec: VerbSpec, target: Actor, shape: String, damage_type: String
) -> String:
	if target == null:
		return "fail"
	var attack := Attack.from_shape(shape, spec.power, damage_type)
	# D-BIGBLOW: read off the striker, never off the aim, which a client writes (D-AUTH).
	var striker := attacker as EnemySquare
	if striker != null:
		attack.power *= striker.big_blow.swing()
	if target.is_iframe_active():
		if target is PlayerActor:
			Clash.note_chosen_dodge(attacker, target)
		_stamp_strike(attacker, target, false)
		return "fail"
	if not attack.lands_on(target.height_layer):
		_stamp_strike(attacker, target, false)
		return "fail"
	var record := {}
	spec.set_meta(Clash.META_KEY, record)
	var reaction := Clash.react(attacker, target, record)
	if reaction == Clash.DODGE or reaction == Clash.COUNTER:
		if reaction == Clash.COUNTER:
			Clash.answer_counter(attacker, target, record)
		_stamp_strike(attacker, target, false)
		return "fail"
	var guard: VerbController = target.verb_controller
	if (
		reaction == Clash.NONE
		and guard != null
		and guard.is_parrying()
		and guard.can_afford_parry()
	):
		if target is PlayerActor:
			Clash.note_chosen_block(attacker, target)
		guard.resolve_parry(attacker)
		# D-LADDER: a big blow's own stumble stands in for the parry's fixed stagger.
		if striker == null or not striker.big_blow.is_striking():
			attacker.stagger(guard.verb_params.parry_stagger_ms)
		_stamp_strike(attacker, target, false)
		return "fail"
	var multiplier := 1.0
	var blocked := (reaction == Clash.BLOCK or target.is_blocking()) and guard != null
	if blocked:
		multiplier = guard.modified_spec(VerbParams.BLOCK).power
	_stamp_attacker(attacker, target)
	var damage := attack.power * multiplier
	var gap := opposition_multiplier(attacker, target)
	damage *= gap
	var typed := 1.0
	if attack.damage_type != "":
		typed = attack.damage_multiplier(target.resist)
		damage *= typed
	attacker.strike_dealt.emit(target, damage, attack.power, blocked, attack.damage_type)
	# The rider's strength (D-RIDERSCALE) is the blow's final multiplier, power
	# left out: it can be 0, and a blocked blow must not debuff at full strength.
	deal(
		target, damage, attacker.actor_id, attack.verb, attack.damage_type, multiplier * gap * typed
	)
	LiveForms.convert(attacker, spec, target, LiveForms.POOL_HP, damage)
	_stamp_strike(attacker, target, true)
	return "success"


## What `attacker`'s governing attribute against `target`'s opposing one scales a
## strike by, read off the contract's opposition table (`ContractLoader.opposition`,
## `{"str": "con"}`). Both reads are live (`ActorAttributes.effective`), so a timed
## `attr.*` modifier moves the gap, and a missing key reads neutral.
static func opposition_multiplier(attacker: Actor, target: Actor) -> float:
	return opposition_multiplier_in(ContractLoader.opposition(), attacker, target)


## `opposition_multiplier` against an explicit `table`: every attribute that
## governs a strike and has a row opposes the table's named attribute on `target`,
## and an empty table is exactly 1.0. The seam a test uses to prove the row is
## read, not restated.
static func opposition_multiplier_in(table: Dictionary, attacker: Actor, target: Actor) -> float:
	var multiplier := 1.0
	for governing: String in ActorAttributes.governing_attributes(VerbParams.STRIKE):
		if table.has(governing):
			multiplier *= Attack.gap_multiplier(
				ActorAttributes.effective(attacker, governing),
				ActorAttributes.effective(target, str(table[governing]))
			)
	return multiplier


## The one door HP damage goes through once it is decided, for a landed strike and
## for a hazard tick (`HazardTick`, RFC 0012 B10) alike: the target takes it,
## attributed to `killer_id`. Damage taken does not move exhaustion
## (D-EXHAUST). Resistance is the caller's, already folded into `damage`, so this
## has no typed branch. Returns `damage`.
##
## `blow_verb` and `blow_type` are what the target's killing blow reports if this
## one empties it (RFC 0013 B2, `KillingBlow`): "" for the verb means none on
## record, and `blow_type` is the engine type, "" when untyped.
##
## `rider_strength` is the blow's final multiplier, worked out by `resolve` and
## never recomputed here. Above 0.0 it attaches `blow_type`'s rider to a target
## still standing, after the damage (a dead hostile or a
## downed player gets nothing). The default 0.0 attaches nothing; `resolve` and
## `HazardTick._tick` pass the blow's or tick's strength. The attach is the
## authority's: `request_verb` refuses a non-authority, and
## `StatModifiers.set_timed` is a no-op on a replica (D-AUTH).
static func deal(
	target: Actor,
	damage: float,
	killer_id: String,
	blow_verb: String,
	blow_type: String,
	rider_strength := 0.0
) -> float:
	target.take_damage(damage, killer_id, blow_verb, blow_type)
	if rider_strength > 0.0 and target.hp > 0.0:
		BlowRider.attach(target, blow_type, rider_strength)
	return damage


## Writes the strike's type onto its Event, and the resistance it met when the
## blow landed. A no-op for an untyped strike, so its Event gains no key and its
## key order is unchanged. `resist_applied` comes from `Attack.resist_for`, the
## function the damage multiplier reads, so the Event never reports a figure the
## damage did not use. Never on a blow that did not land: a dodge, a missed
## height, a parry and a gate refusal read no resistance.
static func stamp(event: Dictionary, damage_type: String, target: Actor, landed: bool) -> void:
	if damage_type.is_empty():
		return
	event[ContractVocabulary.DAMAGE_TYPE_FIELD] = damage_type
	if landed:
		event[ContractVocabulary.EVENT_RESIST_APPLIED_FIELD] = Attack.resist_for(
			damage_type, target.resist
		)


## Where this body's swing reached, left on the body that swung — the mirror of
## `_stamp_attacker`, which leaves where a blow came from on the body that took
## it. Stamped at every reachable exit, whiffs included: an arc that only drew
## on a hit would teach the player nothing about the swings that missed, which
## are the ones worth learning from.
##
## The `target == null` guard at the top of `resolve()` stays un-stamped —
## `VerbController._gate()`'s range check already requires a non-null target for
## a targeted verb, so there is no swing there to report.
static func _stamp_strike(attacker: Actor, target: Actor, landed: bool) -> void:
	attacker.last_strike_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
	var toward := target.global_position - attacker.global_position
	attacker.last_strike_direction = (
		Vector2.RIGHT if toward.is_zero_approx() else toward.normalized()
	)
	attacker.last_strike_landed = landed


## Where the blow came from, left on the body that took it. Only the knockback
## lurch reads it, and only for its direction — this is not a relationship the
## game models, it is one frame's worth of "that way".
static func _stamp_attacker(attacker: Actor, target: Actor) -> void:
	target.last_hit_from_position = attacker.global_position
