class_name DownedPanelParams
extends Resource

## What each downed panel option costs and how often it lands (D-DOWNED). A
## ceiling cost is spent off `hp_max` — never the empty pool — so a downed body
## trades the size of its recovery for the chance to act; a skill cost is spent
## off one skill's proficiency, and a scar always costs one scar (D-SACRIFICE,
## RFC 0007 B2). Every number here
## is a starting value, not a balance answer: no `D-*` decision pins one, so each
## is `@export`ed and doc-commented rather than buried as a literal. Tune at
## hardening.
##
## The fields are named `<option>_cost`, `<option>_skill_cost` and
## `<option>_chance` after the
## contract's own option names (`common.json#/$defs/downed_option`), which is
## what lets `DownedResolver` read them by name.

## HP off the ceiling per attempt. The cheapest of the four sets the ceiling at
## which nothing is payable and the body dies instead (D-DEATH). Tune at
## hardening.
@export var struggle_cost: float = 10.0
@export var aggress_cost: float = 15.0
@export var escape_cost: float = 10.0
@export var call_out_cost: float = 5.0

## Proficiency off the named skill per attempt, when a skill pays instead of the
## ceiling (D-SACRIFICE). Placeholders equal to the ceiling costs above, not a
## balance answer: a skill with any proficiency left can pay, and the sacrifice
## stops at zero. Tune at hardening.
@export var struggle_skill_cost: float = 10.0
@export var aggress_skill_cost: float = 15.0
@export var escape_skill_cost: float = 10.0
@export var call_out_skill_cost: float = 5.0

## The odds each rolled option lands, drawn on the authority from the run seed.
## `call_out` has none: it never rolls. It lands only when the dead pay an
## ember for it (D-EMBER), and fails otherwise — no living answerer exists
## until a later ticket lands D-ORDER. Tune at hardening.
@export var struggle_chance: float = 0.35
@export var aggress_chance: float = 0.5
@export var escape_chance: float = 0.5

## What a landed struggle stands the body back up with, capped at the ceiling
## that is left. Tune at hardening.
@export var struggle_stand_hp: float = 10.0

## What a landed call out stands the body back up with, capped at the ceiling
## that is left, when the dead answer for an ember (D-EMBER). Tune at
## hardening.
@export var call_out_stand_hp: float = 10.0

## What a landed aggress deals to the body that downed this one. Tune at
## hardening.
@export var aggress_damage: float = 10.0

## D-RATCHET (RFC 0007 B4): the downing ordinal (counting from 1) at which the
## ratchet starts lowering struggle_chance. Downings before this one struggle
## at the unmodified struggle_chance. Tune at hardening.
@export var ratchet_engage_at: int = 2

## How much struggle_chance falls per downing at or past ratchet_engage_at.
## Tune at hardening.
@export var ratchet_step: float = 0.05

## The lowest struggle_chance the ratchet can fall to, however many downings
## this run holds. Tune at hardening.
@export var ratchet_floor: float = 0.1
