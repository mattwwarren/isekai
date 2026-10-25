class_name Attack
extends RefCounted

## One resolved swing's worth of parameters. Built on the authority and thrown
## away there — an Attack is never replicated, only its consequences are.

## `shape` drives the height rule: a sweep is low and a swing is high, so jump
## and crouch each answer exactly one of them.
const SHAPE_SWEEP := "sweep"
const SHAPE_SWING := "swing"
## Mirror of `oracle/isekai_oracle/contract/common.py`'s DISABLED_DAMAGE_TYPES:
## contract types with no engine effect yet (RFC 0012 A3, D-TYPE). A strike
## carrying one reaches the engine untyped. D-SPLIT keeps the runtimes
## independent, so enabling one edits both, and
## `contract/fixtures/strike_typing/01_vectors.json` holds the two to one list.
const DISABLED_TYPES := ["dark", "light"]
## What a plain strike's HP damage is scaled by at the top of the gap curve
## (RFC 0013 B1, D-OPPOSE, an RFC 0013 proposal not yet in ARCHITECTURE.md). Tuning,
## not contract: the oracle sim's twin constant (RFC 0013 A2) holds the same value,
## and a retune edits both. Twice the gap makes equal attributes exactly 1.0.
const OPPOSITION_FACTOR := 2.0

var verb := "strike"
var layer := HeightLayer.GROUND
var all_layers := false
var misses_layer: Variant = null
var power := 0.0
var actor_id := ""
var target_id := ""
var resolve_at_ms := 0
var shape := ""
## The strike's type (RFC 0012 B4, D-TYPE), "" when untyped, the way `shape` is
## "" when unnamed. Never a disabled type: see `from_shape`.
var damage_type := ""


## An unnamed shape reaches every layer: a player's own strike is aimed, not
## telegraphed, so there is no tell for jump or crouch to read.
##
## Callers pass `engine_type(raw)` as `p_damage_type`, never a raw type, so a
## disabled type is never stored here and `damage_multiplier` needs no guard of
## its own.
static func from_shape(attack_shape: String, power_value: float, p_damage_type := "") -> Attack:
	var attack := Attack.new()
	attack.shape = attack_shape
	attack.power = power_value
	attack.damage_type = p_damage_type
	attack.layer = HeightLayer.GROUND
	match attack_shape:
		SHAPE_SWEEP:
			attack.misses_layer = HeightLayer.AIRBORNE
		SHAPE_SWING:
			attack.misses_layer = HeightLayer.CROUCHED
		_:
			attack.all_layers = true
	return attack


func lands_on(target_layer: int) -> bool:
	return HeightLayer.attack_lands(layer, all_layers, misses_layer, target_layer)


## The type the engine acts on: "" for an untyped strike, for a disabled type and
## for anything outside the contract's set, else `raw` itself.
static func engine_type(raw: String) -> String:
	if raw in DISABLED_TYPES or raw not in ContractLoader.damage_types():
		return ""
	return raw


## The target's resistance to `type`, held to the resistance range: 0.0 when the
## table names no entry. The one place the clamp lives, so the damage multiplier
## and the Event's `resist_applied` can never read two different figures. The
## clamp is the identity for contract-valid data and stops a bad table healing.
static func resist_for(type: String, target_resist: Dictionary) -> float:
	return clampf(
		float(target_resist.get(type, 0.0)),
		ContractFloorChecks.RESIST_MIN,
		ContractFloorChecks.RESIST_MAX
	)


## What this blow's HP damage is multiplied by: exactly 1.0 untyped, else
## 1 minus the target's resistance to the type, in [0, 2].
func damage_multiplier(target_resist: Dictionary) -> float:
	if damage_type.is_empty():
		return 1.0
	return multiplier_for(damage_type, target_resist)


## The multiplier a blow of `type` would carry against `target_resist`, with the
## untyped guard left to the caller: 1 minus the clamped resistance. The one
## formula `damage_multiplier` and `weakness_of` both read, so what observe
## reveals can never drift from what a strike deals.
static func multiplier_for(type: String, target_resist: Dictionary) -> float:
	return 1.0 - resist_for(type, target_resist)


## What an attacker's attribute against the target's opposing attribute scales a
## blow's HP damage by: `OPPOSITION_FACTOR * gap(attacker, target)`. Exactly 1.0
## when the two are equal (`gap(a, a)` is exactly 0.5), and inside (0, 2) for any
## finite pair, so a pair and its reverse sum to 2. Pure: the Actor-aware read
## that picks the two attributes is `StrikeSwing.opposition_multiplier`.
static func gap_multiplier(attacker_value: float, target_value: float) -> float:
	return OPPOSITION_FACTOR * GapCurve.gap(attacker_value, target_value)


## The one word observe reveals (RFC 0012 B5, D-TYPE): the type this body is most
## weak to, "" when it has none. It is the type whose B4 multiplier is greatest
## and above 1.0, so it names a type a strike really deals extra damage with. A
## disabled type is skipped through `engine_type`: a `dark` weakness is legal in a
## floor's table and B4 deals nothing extra with it, so revealing it would be a
## lie. A tie goes to the earlier type in the contract's vocabulary, so every peer
## reads one word from one table whatever order a replicated dictionary arrived in.
static func weakness_of(target_resist: Dictionary) -> String:
	var weakest := ""
	var greatest := 1.0
	for type: String in ContractLoader.damage_types():
		if engine_type(type).is_empty():
			continue
		var multiplier := multiplier_for(type, target_resist)
		if multiplier > greatest:
			weakest = type
			greatest = multiplier
	return weakest
