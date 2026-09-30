class_name VerbParams
extends Resource

## The thirteen fixed verbs and their costs (D-VERBS). A column a verb does not
## use is zero rather than absent, so `get_spec` never returns a partial shape.
##
## The ids below are the one definition of each verb's spelling. Pass these, not a
## string literal, wherever a verb id is handed to `VerbController.modified_spec`
## or `get_spec`; `test_verb_id_literals` fails a literal in gameplay code.

const DODGE := "dodge"
const STRIKE := "strike"
const BLOCK := "block"
const PARRY := "parry"
const SPRINT := "sprint"
const JUMP := "jump"
const CROUCH := "crouch"
const SNEAK := "sneak"
const OBSERVE := "observe"
const PERSUADE := "persuade"
const INTIMIDATE := "intimidate"
const DECEIVE := "deceive"
const SOOTHE := "soothe"

## Declaration order is the order `verbs()` reports.
const VERB_IDS: Array[String] = [
	DODGE,
	STRIKE,
	BLOCK,
	PARRY,
	SPRINT,
	JUMP,
	CROUCH,
	SNEAK,
	OBSERVE,
	PERSUADE,
	INTIMIDATE,
	DECEIVE,
	SOOTHE,
]

## Block's `power` is its damage multiplier. Every cooldown is in the acting
## body's own turns (D-COOLDOWN): the shipped milliseconds at 700 ms to the turn,
## rounded up. D-WINDOW removed the response windows; a dodge or block answers
## the attacks that land before the body's own next decision instead.
@export var dodge: VerbSpec = VerbSpec.make(22.0, 140.0, 1, 0.0)
@export var strike: VerbSpec = VerbSpec.make(15.0, 64.0, 1, 12.0)
@export var block: VerbSpec = VerbSpec.make(6.0, 0.0, 0, 0.7)
@export var parry: VerbSpec = VerbSpec.make(10.0, 0.0, 1, 0.0)
@export var sprint: VerbSpec = VerbSpec.make(4.0, 0.0, 0, 0.0)
@export var jump: VerbSpec = VerbSpec.make(12.0, 90.0, 1, 0.0)
@export var crouch: VerbSpec = VerbSpec.make(0.0, 0.0, 0, 0.0)
@export var sneak: VerbSpec = VerbSpec.make(0.0, 0.0, 0, 0.0)
@export var observe: VerbSpec = VerbSpec.make(3.0, 260.0, 2, 0.0)
@export var persuade: VerbSpec = VerbSpec.make(18.0, 200.0, 2, 10.0)
@export var intimidate: VerbSpec = VerbSpec.make(20.0, 220.0, 2, 14.0)
@export var deceive: VerbSpec = VerbSpec.make(16.0, 200.0, 3, 12.0)
@export var soothe: VerbSpec = VerbSpec.make(14.0, 180.0, 3, 8.0)

## How long a parried attacker cannot act. Not a per-verb column: it is the
## consequence of a parry, not a cost of one.
@export var parry_stagger_ms: int = 700


## Null for anything outside the fixed thirteen — an unknown verb is a
## validation failure, never a default-shaped spec.
func get_spec(verb: String) -> VerbSpec:
	if not verb in VERB_IDS:
		return null
	return get(verb) as VerbSpec


## A fresh array each call: callers (`backlash_remap`, `debug_loadout`) may mutate
## what they get, and `VERB_IDS` is not theirs to change.
func verbs() -> Array:
	return VERB_IDS.duplicate()
