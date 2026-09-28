class_name VerbSpec
extends Resource

## One verb's four tunable numbers. The field names are the leaves of the
## contract's `verb.<name>.*` target paths, so a balance effect the oracle
## invents addresses exactly these.

@export var cost: float = 0.0
## Shadows the global `range()` on purpose: the contract target path is
## `verb.<name>.range`, and a second name for it would be a second vocabulary.
@export var range: float = 0.0
## How many of the acting body's own turns pass before the verb is ready again
## (D-COOLDOWN). The turn it fires on is the first of them, so 1 is ready on the
## next turn and 0 has no cooldown at all.
@export var cooldown_turns: int = 0
@export var power: float = 0.0


static func make(p_cost: float, p_range: float, p_cooldown_turns: int, p_power: float) -> VerbSpec:
	var spec := VerbSpec.new()
	spec.cost = p_cost
	spec.range = p_range
	spec.cooldown_turns = p_cooldown_turns
	spec.power = p_power
	return spec
