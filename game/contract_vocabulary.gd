class_name ContractVocabulary
extends RefCounted

## Shared identifiers from the contract vocabulary that are also used by game
## generation and validation code.
const EVENT_ID_FIELD := "id"
const EVENT_TICKS_FIELD := "t_ticks"
const EVENT_ACTOR_TURN_FIELD := "actor_turn"
const EVENT_ACTOR_FIELD := "actor"
const EVENT_VERB_FIELD := "verb"
const EVENT_OUTCOME_FIELD := "outcome"
const EVENT_TARGET_FIELD := "target"
const EVENT_OBSERVERS_FIELD := "observers"
const EVENT_SKILLS_FIRED_FIELD := "skills_fired"
const OVERKILL_FIELD := "overkill"
const DAMAGE_TYPE_FIELD := "damage_type"
## The resistance that scaled a landed typed strike (RFC 0012 B4); requires `damage_type`.
const EVENT_RESIST_APPLIED_FIELD := "resist_applied"
const EVENT_CTX_FIELD := "ctx"
const MINIBOSS_EVENT_KIND := "miniboss"
const BRAVEST_ARCHETYPE := "the-bravest"
