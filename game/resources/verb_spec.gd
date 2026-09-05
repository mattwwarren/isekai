class_name VerbSpec
extends Resource

## One verb's five tunable numbers. The field names are the leaves of the
## contract's `verb.<name>.*` target paths, so a balance effect the oracle
## invents addresses exactly these.

@export var cost: float = 0.0
@export var window_ms: int = 0
## Shadows the global `range()` on purpose: the contract target path is
## `verb.<name>.range`, and a second name for it would be a second vocabulary.
@export var range: float = 0.0
@export var cooldown_ms: int = 0
@export var power: float = 0.0


static func make(
	p_cost: float, p_window_ms: int, p_range: float, p_cooldown_ms: int, p_power: float
) -> VerbSpec:
	var spec := VerbSpec.new()
	spec.cost = p_cost
	spec.window_ms = p_window_ms
	spec.range = p_range
	spec.cooldown_ms = p_cooldown_ms
	spec.power = p_power
	return spec
