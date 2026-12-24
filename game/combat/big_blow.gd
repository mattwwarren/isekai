extends RefCounted

## One body's big blow for the fight it is in (RFC 0021 B2, D-BIGBLOW): how many of its
## prepared strikes have resolved, and whether the blow is spent. Authority only and not
## replicated; peers read `EnemySquare.big_blow_tell`. Draws nothing.
##
## A strike counts once it is swung: it reached `StrikeSwing.resolve`, or the gate refused
## it for range alone. A cancelled strike, and one refused for any other reason, counts
## for nothing, so the blow stays owed.
##
## No `class_name`: `EnemySquare` preloads it, and nothing else names the type.

const SPEND := "big_blow"
const POWER_FACTOR := 2.0
## Which strike of a fight is the blow.
const STRIKE_NUMBER := 2

var strikes := 0
var spent := false
var _striking := false
var _thrown := false


## Whether the blow is among the body's next `occurrences` strikes.
func due(spends: Array[String], occurrences: int) -> bool:
	return SPEND in spends and not spent and strikes + occurrences >= STRIKE_NUMBER


## Brackets one prepared strike with `close`. `big` makes it the blow.
func open(big: bool) -> void:
	_striking = big
	_thrown = false


## The strike was swung. Returns what its power is multiplied by.
func swing() -> float:
	_thrown = true
	return POWER_FACTOR if _striking else 1.0


func is_striking() -> bool:
	return _striking


## Counts the strike if it was swung. True when that spent the blow.
func close() -> bool:
	var spent_now := _thrown and _striking
	if _thrown:
		strikes += 1
	if spent_now:
		spent = true
	_striking = false
	return spent_now


## A new fight. The lost action a spent blow still owes is the body's
## (`GuardedBody.owed_blow_until_turn`), and outlives this.
func reset() -> void:
	strikes = 0
	spent = false
