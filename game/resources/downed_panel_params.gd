class_name DownedPanelParams
extends Resource

## What each downed panel option costs and how often it lands (D-DOWNED). Every
## cost is spent off `hp_max` — the ceiling, never the empty pool — so a downed
## body trades the size of its recovery for the chance to act. Every number here
## is a starting value, not a balance answer: no `D-*` decision pins one, so each
## is `@export`ed and doc-commented rather than buried as a literal. Tune at
## hardening.
##
## The fields are named `<option>_cost` and `<option>_chance` after the
## contract's own option names (`common.json#/$defs/downed_option`), which is
## what lets `DownedResolver` read them by name.

## HP off the ceiling per attempt. The cheapest of the four sets the ceiling at
## which nothing is payable and the body dies instead (D-DEATH). Tune at
## hardening.
@export var struggle_cost: float = 10.0
@export var aggress_cost: float = 15.0
@export var escape_cost: float = 10.0
@export var call_out_cost: float = 5.0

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
