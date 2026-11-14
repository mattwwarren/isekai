class_name ContractSkillXpChecks
extends RefCounted

## A body's skill XP toward its next offer on a `refresh` (`skill_xp`, RFC 0017
## A2, proposal D-SKILLXP, not yet in ARCHITECTURE.md). Split out of
## `ContractLinkChecks` the way `ContractAttributeChecks` was: the link file owns
## the envelope and the other payloads, and this owns the skill XP shape.
## Stateless.
##
## This build validates the field and reads nothing from it: B1 (#1066) is the
## consumer, and only that build lists the `skill_xp` capability, so an oracle
## never sends this build the field. `earned` is a whole number of at least 0
## with no maximum, and can exceed `required`; `required` is a whole number of at
## least 1. A game opens an offer when `earned` is at least `required` (B1).

const SKILL_XP_FIELD := "skill_xp"
const EARNED_FIELD := "earned"
const REQUIRED_FIELD := "required"
const SKILL_XP_KEYS := [EARNED_FIELD, REQUIRED_FIELD]


## Both keys required together, the way `slots`'s are: an object naming only
## `earned` could not be told apart from one reporting a default threshold.
static func validate_skill_xp(skill_xp: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(skill_xp, SKILL_XP_KEYS, [], where, errors):
		return
	ContractChecks.integer(skill_xp, EARNED_FIELD, 0.0, where, errors)
	ContractChecks.integer(skill_xp, REQUIRED_FIELD, 1.0, where, errors)
