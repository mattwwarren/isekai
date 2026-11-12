class_name EffectSupport
extends RefCounted

## Typed-effect builders shared by the suites that grant a skill carrying a
## damage type. Not a test suite itself; `scripts/game-tests.sh` excludes it.
## Lives apart from `TestSupport` so that file does not regrow toward gdlint's
## `max-file-lines`. Promoted from `test_blow_rider.gd`, where the same two
## builders were private (RFC 0015 B3).

const DAMAGE_TYPE := "damage_type"


## `verb.strike.power` times `power`, typed `damage_type` unless that is empty.
static func strike_effect(damage_type: String, power: float = 1.0) -> Dictionary:
	var extra := {DAMAGE_TYPE: damage_type} if damage_type != "" else {}
	return effect("verb.strike.power", "mul", power, extra)


## One effect row in the skill contract's shape: `target`, `op`, `value`, with
## `when` null and `duration` instant; `extra` lands last.
static func effect(
	target: String, op: String, value: Variant, extra: Dictionary = {}
) -> Dictionary:
	var row := {"target": target, "op": op, "value": value, "when": null, "duration": "instant"}
	for key in extra:
		row[key] = extra[key]
	return row
