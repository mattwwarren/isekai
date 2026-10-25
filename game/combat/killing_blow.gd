class_name KillingBlow
extends RefCounted

## The blow that emptied a body's bar (RFC 0013 B2, D-OVERKILL): its overkill,
## its verb and its damage type. Measured once, by the authority (D-AUTH), at the
## death edge in `Actor.take_damage`: for a player that is the downing blow
## (D-DOWNED), kept on the body until its later death reports it. Never
## replicated and never computed on a remote client. One measurement feeds both
## readers RFC 0013 names: the death frame the oracle's record folds (A3) and the
## mist every peer sees (B3). The mist reads `dissolves_to_mist()` here, on the
## authority, through the verdict `GameOverFlow` replicates as
## `Actor.dissolves_to_mist`; a client never reads this value.
##
## A thin value like `Attack`: the record has to outlive the swing that made it,
## and a hazard tick has no `Attack` at all. `Actor` holds one in
## `killing_blow`, and its public-method ceiling is why the formula lives here.

## An exact kill. Overkill never reads below it: the contract's minimum.
const MIN_OVERKILL := 1.0
## The verb a blow with none on record reports. A hazard is not a verb, but the
## contract requires one of the thirteen; the `hazard:` killer id is what tells a
## hazard kill apart from a real strike.
const DEFAULT_VERB := VerbParams.STRIKE
## The overkill at or above which a first blow from full HP dissolves the body to
## mist (RFC 0013 D-OVERKILL, B3). Tuning, not contract: E1 retunes it.
const MIST_OVERKILL_THRESHOLD := 3.0

var overkill := MIN_OVERKILL
var verb := DEFAULT_VERB
## The engine type the blow carried, "" when untyped (and then absent from the
## frame, never null).
var damage_type := ""
## Whether the body stood at its full `hp_max` before this blow, which is what
## "the killing blow was its first hit" reads as. Exact today only because no
## path refills a damaged hostile (heals and rests write players alone, and
## `StatModifiers` only lowers HP); a future hostile heal or regeneration path
## must add a never-damaged flag instead. The authority's alone, like the rest
## of this record: never replicated and never in `report_fields()`.
var from_full_hp := false


## The blow of `damage` into a body that had `hp_before`: overkill is the one
## over the other, never below `MIN_OVERKILL`, and a body with no HP before the
## blow reads as an exact kill. An empty `blow_verb` means none on record.
## `hp_max` is the body's maximum; left at 0 the blow never reads as one from
## full HP.
static func measure(
	damage: float, hp_before: float, blow_verb := "", blow_type := "", hp_max := 0.0
) -> KillingBlow:
	var blow := KillingBlow.new()
	if hp_before > 0.0:
		blow.overkill = maxf(MIN_OVERKILL, damage / hp_before)
	blow.verb = blow_verb if not blow_verb.is_empty() else DEFAULT_VERB
	blow.damage_type = blow_type
	blow.from_full_hp = hp_max > 0.0 and hp_before >= hp_max
	return blow


## What a death with no blow on record reports: an exact, untyped strike. Only a
## death reached without a downing or killing edge (a direct `handle_death`)
## has none; every death the game reaches through `take_damage` is measured.
static func unmeasured() -> KillingBlow:
	return KillingBlow.new()


## Whether this blow dissolves its body to mist: its first hit, from full HP, at
## or above `MIST_OVERKILL_THRESHOLD`. Only the blow's half of the rule; which
## bodies may mist at all is `GameOverFlow`'s.
func dissolves_to_mist() -> bool:
	return from_full_hp and overkill >= MIST_OVERKILL_THRESHOLD


## The keys this blow adds to a `death` frame, under the contract's names.
## `damage_type` rides only when the blow was typed.
func report_fields() -> Dictionary:
	var fields := {
		ContractVocabulary.OVERKILL_FIELD: overkill,
		ContractVocabulary.EVENT_VERB_FIELD: verb,
	}
	if not damage_type.is_empty():
		fields[ContractVocabulary.DAMAGE_TYPE_FIELD] = damage_type
	return fields
