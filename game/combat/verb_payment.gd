class_name VerbPayment
extends RefCounted

## What an infused or plain verb costs, and which pool pays for it (D-FALLBACK,
## D-INFUSE, D-RED; RFC 0015 B3). `route` is the single source of truth: the gate
## (`can_start`), the roll (`ShortPool.of`) and the charge (`charge`) all read it,
## so they cannot disagree about which pool a press is paid from.
##
## The per-resolution state, which infusion was chosen and whether the fallback was
## paid, rides on the effective VerbSpec as a `Plan` (the same per-resolution
## duplicate `apply_drift` and the woozy fold already mutate). A caller that holds no
## plan, such as a test calling `_gate` with a bare spec, reads as a plain verb.

## Which pool pays for a press. NORMAL: body pays the cost, mana the infusion. RED_MANA:
## the verb is short in mana (infused), rolled against mana. FALLBACK: mana pays the
## whole unit at the markup, body untouched. RED_BODY: neither pool pays, rolled
## against body.
enum Route { NORMAL, RED_MANA, FALLBACK, RED_BODY }

## The infusion's mana is this share of the AUTHORED spec cost, so no skill fold,
## verb modifier or momentum discount ever shrinks it (D-MOMENTUM: mana is never
## discounted). The fallback is priced on the undiscounted unit too (`Plan.full_cost`):
## only the body-pool gate, the roll and the body charge read the discounted cost.
## E1-tunable.
const INFUSION_MANA_SHARE := 0.5
## The fallback markup runs from `FALLBACK_MARKUP_MAX` at a mana pool no bigger than
## the body pool down to `FALLBACK_MARKUP_MIN` at a mana pool twice the body pool.
const FALLBACK_MARKUP_MAX := 2.0
const FALLBACK_MARKUP_MIN := 1.25
const FALLBACK_RATIO_LOW := 1.0
const FALLBACK_RATIO_HIGH := 2.0

const META_KEY := "verb_payment"


## Per-resolution payment state: the chosen infusion and whether the fallback was paid.
class Plan:
	extends RefCounted

	var type := ""
	var infusion_mana := 0.0
	var fallback_paid := false
	## The pre-discount body unit (RFC 0015 B4), the basis of the fallback price. Equal
	## to the effective cost for a press no momentum discount touched.
	var full_cost := 0.0


## Attaches the plan for this resolution and returns the strike type it carries. A
## valid infused strike returns the infusion type, which overrides a skill-typed
## strike, since `infused_type` must equal `damage_type` (README). Every other press
## returns `strike_type` unchanged.
static func begin(
	actor: Actor,
	verb: String,
	spec: VerbSpec,
	effective: VerbSpec,
	aim: Dictionary,
	strike_type: String
) -> String:
	var plan := Plan.new()
	var damage_type := Infusion.chosen_type(actor, verb, aim)
	if not damage_type.is_empty():
		plan.type = damage_type
		plan.infusion_mana = infusion_mana(spec)
	plan.full_cost = float(
		effective.get_meta(VerbMomentumComponent.UNDISCOUNTED_COST_META, effective.cost)
	)
	effective.set_meta(META_KEY, plan)
	if verb == VerbParams.STRIKE and not damage_type.is_empty():
		return damage_type
	return strike_type


## The mana an infusion of `spec` costs. `begin` (the authority) and the affordability
## hint (the client) both read it, so there is one cost source.
static func infusion_mana(spec: VerbSpec) -> float:
	return maxf(0.0, INFUSION_MANA_SHARE * spec.cost)


## Whether an infused press of `spec` is short in mana now: the infusion costs something
## and the actor's mana cannot cover it. A pure read.
static func infusion_short(actor: Actor, spec: VerbSpec) -> bool:
	var infusion := infusion_mana(spec)
	return infusion > 0.0 and not actor.mana_component.can_spend(infusion)


## The markup a fallback pays over the body price, from the actor's own pools.
## `ratio` is mana over body; both pools at or below zero fall through to the top
## markup, since nothing is payable then anyway.
static func fallback_markup(mana_max: float, body_max: float) -> float:
	if body_max <= 0.0:
		return FALLBACK_MARKUP_MIN if mana_max > 0.0 else FALLBACK_MARKUP_MAX
	var ratio := mana_max / body_max
	var t := clampf(
		(ratio - FALLBACK_RATIO_LOW) / (FALLBACK_RATIO_HIGH - FALLBACK_RATIO_LOW), 0.0, 1.0
	)
	return lerpf(FALLBACK_MARKUP_MAX, FALLBACK_MARKUP_MIN, t)


## The route `effective` takes for `actor` now. Pure: it reads the pools and the plan
## and spends nothing. The truth table is in the plan (Design, "The routing rule").
static func route(actor: Actor, effective: VerbSpec) -> int:
	var cost := effective.cost
	var infusion := _infusion_mana(effective)
	var body := actor.body_component
	var mana := actor.mana_component
	var markup := _markup(actor)
	var can_body := body.can_spend(cost)
	var can_infusion := infusion == 0.0 or mana.can_spend(infusion)
	var full := _full_cost(effective)
	var can_fallback := full > 0.0 and mana.can_spend(markup * (full + infusion))
	if can_body and can_infusion:
		return Route.NORMAL
	if can_body:
		return Route.RED_MANA
	if can_fallback:
		return Route.FALLBACK
	return Route.RED_BODY


## Whether the press resolves without a roll: the NORMAL and FALLBACK routes. Read by
## the gate, so a RED route is the gate's "lacking" and becomes a roll in `_resolve`.
static func can_start(actor: Actor, effective: VerbSpec) -> bool:
	var picked := route(actor, effective)
	return picked == Route.NORMAL or picked == Route.FALLBACK


## Pays for one resolution that reached `_apply`. Recomputes the route, which is
## unchanged since the gate because a roll spends nothing. A RED route charges the
## whole unit as a success would (D-RED), each pool flooring at its own minus-max.
static func charge(actor: Actor, effective: VerbSpec) -> void:
	var plan := plan_of(effective)
	var infusion := _infusion_mana(effective)
	var cost := effective.cost
	match route(actor, effective):
		Route.FALLBACK:
			actor.mana_component.spend(_markup(actor) * (_full_cost(effective) + infusion))
			if plan != null:
				plan.fallback_paid = true
		_:
			actor.body_component.spend(cost)
			if infusion > 0.0:
				actor.mana_component.spend(infusion)


## Writes the infusion stamps onto this resolution's `ctx`. `infused_type` whenever the
## selection was honoured, even on a refused or missed press (as `damage_type` is). `fallback`
## only when the fallback charge actually happened, and never as false.
static func stamp(ctx: Dictionary, effective: VerbSpec) -> void:
	var plan := plan_of(effective)
	if plan == null:
		return
	if not plan.type.is_empty():
		ctx[ContractConditionChecks.EVENT_CTX_INFUSED_TYPE_FIELD] = plan.type
	if plan.fallback_paid:
		ctx[ContractConditionChecks.EVENT_CTX_FALLBACK_FIELD] = true


## An infused social verb that reached `_apply` against a live target attaches its
## rider at the target's resistance multiplier. `SocialResolution` returns "success"
## for any non-null target, so this means "reached apply". Applied after
## `_stamp_social`, which needs the same `social_outcome`.
static func attach_social_rider(effective: VerbSpec, target: Actor, social_outcome: String) -> void:
	var plan := plan_of(effective)
	if plan == null or plan.type.is_empty():
		return
	if social_outcome != "success" or target == null or target.hp <= 0.0:
		return
	BlowRider.attach(target, plan.type, Attack.multiplier_for(plan.type, target.resist))


## The plan attached to `effective`, or null when none is (a bare spec in a test).
static func plan_of(effective: VerbSpec) -> Plan:
	if effective == null or not effective.has_meta(META_KEY):
		return null
	return effective.get_meta(META_KEY) as Plan


static func _infusion_mana(effective: VerbSpec) -> float:
	var plan := plan_of(effective)
	return 0.0 if plan == null else plan.infusion_mana


## The undiscounted body unit the fallback is priced on: the plan's `full_cost`, or
## the spec's own cost when no plan is attached (a bare spec in a test).
static func _full_cost(effective: VerbSpec) -> float:
	var plan := plan_of(effective)
	return effective.cost if plan == null else plan.full_cost


static func _markup(actor: Actor) -> float:
	return fallback_markup(
		actor.mana_component.mana_params.max_mana, actor.body_component.body_params.max_body
	)
