class_name VerbMomentumComponent
extends Node

## Verb momentum (proposal D-MOMENTUM, RFC 0015 B4; not yet in ARCHITECTURE.md):
## each consecutive decision of the same verb discounts that verb's body cost by
## `min(CAP, STEP x streak)`, where the streak is the count of prior consecutive
## same-verb decisions this body took. A different verb, a miss or HP damage taken
## resets the run. Not to be confused with movement momentum (D-MOVE,
## `MovementComponent`), which is velocity and friction.
##
## Authority only (D-AUTH): this node has no RPC, is in no synchronizer config and
## is written only from `VerbController._resolve` (reached through `request_verb`
## behind `SenderGuard`) and `Actor.take_damage`. A client-supplied `aim.streak` is
## never read. This body's own surfaces read the streak on the authority (solo play
## and the listen-server host): `VerbCostReadout` through `streak_for` and
## `preview_cost`, the status strip through `run_verb` and `run_length`. The owning
## peer's panel reads it from `StatusFeed`'s owner-only RPC (RFC 0018 H2, #1085);
## this node itself still has no RPC and is in no synchronizer config. The run
## is a pure function of the decision sequence (D-WALL): no clock, no rng, no ticks.
##
## Composition order of the effective spec, with the step this component adds:
## base spec -> verb modifier (D-VERBMOD) -> skill effects in armed order, or
## `SkillLedger.skills_for` order for a body with no hand -> momentum discount
## (here, the last step of `EffectInterpreter.effective_spec`) -> the per-resolution
## backlash and exhaustion adjustments `VerbController` makes.
## The `EffectInterpreter` class docstring lists the order without the momentum
## step; this comment is the record of where it sits. The discount touches
## `spec.cost` (body) only. Mana is never discounted: the infusion share is taken
## from the authored spec, a skill's `costs.mana` is untouched, and the fallback
## (D-FALLBACK) is priced on the undiscounted unit `discount` leaves in the spec
## meta under `UNDISCOUNTED_COST_META` for `VerbPayment` to read.
##
## `discount` records `_begun_streak` and `_begun_epoch` here as a side effect of
## being called from a static composition function. `VerbController._resolve` is
## the only production caller of `EffectInterpreter.effective_spec`; any other
## caller would clobber that recorded state, so one must not be added without
## moving the recording.
##
## Outcome rule, over the contract's closed `outcome` enum: only `fail` resets the
## run. `success` and `partial` both advance it (`partial` is not a miss). A value
## outside the enum is schema-invalid; it would advance, since the rule is "reset
## on `fail` only". The epoch guard covers damage taken mid-resolution: a reset
## between `discount` and `settle` keeps `settle` from advancing the run.

## E1-tunable; starting values from D-MOMENTUM. The discount added per prior
## same-verb decision.
const STEP := 0.1
## E1-tunable; starting values from D-MOMENTUM. The cap is on the discount, not on
## the streak: the contract's streak is uncapped.
const CAP := 0.4
## Mirrors `contract/schema/common.json` `outcome`: the only value that resets.
const OUTCOME_FAIL := "fail"
## The spec meta key that carries the pre-discount cost to `VerbPayment`.
const UNDISCOUNTED_COST_META := "undiscounted_cost"

## The verb of the current run; empty means no run.
var _last_verb := ""
## Consecutive decisions of `_last_verb`.
var _run := 0
## Bumped on every reset, so a reset mid-resolution is seen by `settle`.
var _epoch := 0
var _begun_streak := 0
var _begun_epoch := 0


static func discount_for(streak: int) -> float:
	return minf(CAP, STEP * float(streak))


func streak_for(verb: String) -> int:
	return _run if verb == _last_verb else 0


## The verb of the current run, or "" with none. A read, for the status strip.
func run_verb() -> String:
	return _last_verb


## The raw run length, uncapped (`CAP` is on the discount, not the run).
func run_length() -> int:
	return _run


## The cost `verb` would be charged for at the current streak, given its pre-discount `cost`.
## Pure: it writes no meta and no epoch, so a chip can ask on every frame. `discount` takes its
## figure from here, so the shown cost and the charged one are one formula.
func preview_cost(verb: String, cost: float) -> float:
	if not TurnBasedCombat.TURN_ACTIONS.has(verb):
		return cost
	return cost * (1.0 - discount_for(streak_for(verb)))


## Hook 1, from `EffectInterpreter.effective_spec`: discounts `spec.cost` for a
## decision verb, after recording the pre-discount cost in the spec meta. A
## non-decision verb's spec is left untouched and carries no meta.
func discount(spec: VerbSpec, verb: String) -> void:
	if not TurnBasedCombat.TURN_ACTIONS.has(verb):
		return
	_begun_streak = streak_for(verb)
	_begun_epoch = _epoch
	spec.set_meta(UNDISCOUNTED_COST_META, spec.cost)
	spec.cost = preview_cost(verb, spec.cost)


## Hook 2, from `VerbController._resolve` once its Event is built: stamps the
## streak the decision was taken at into the Event's ctx, then advances or resets
## the run on the outcome.
func settle(verb: String, event: Dictionary) -> void:
	if not TurnBasedCombat.TURN_ACTIONS.has(verb):
		return
	var ctx: Dictionary = event[ContractVocabulary.EVENT_CTX_FIELD]
	ctx[ContractConditionChecks.EVENT_CTX_STREAK_FIELD] = _begun_streak
	if str(event[ContractVocabulary.EVENT_OUTCOME_FIELD]) == OUTCOME_FAIL:
		reset()
		return
	if _begun_epoch != _epoch:
		reset()
		return
	if verb == _last_verb:
		_run += 1
	else:
		_last_verb = verb
		_run = 1


## Hook 3, from `Actor.take_damage`: HP damage taken resets the run. Guarded on the
## arena's authority, not this node's own: a player body's children carry the
## owning peer's authority (`floor_spawner.gd`), as `Actor._measure_killing_blow`
## notes. A body in no arena is a bare fixture and resets.
func note_damage(amount: float) -> void:
	if amount <= 0.0:
		return
	var arena := Arena.containing(self)
	if arena != null and not arena.is_multiplayer_authority():
		return
	reset()


func reset() -> void:
	_last_verb = ""
	_run = 0
	_epoch += 1
