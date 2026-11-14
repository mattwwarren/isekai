class_name HeldCap
extends RefCounted

## The held cap: how many skills a body may hold, a curve on the deepest floor
## (RFC 0017 S2, proposal D-HELDCAP, not yet in ARCHITECTURE.md). Three through
## floor 10, four on floors 11 to 20, one more every ten floors after. Every
## number is a starting value, tuning, for the operator's E1 report; none is a
## product ruling. A pure function of the floor and nothing else. No consumer
## calls it yet: RFC 0017 wires it in later (A2, B1, A4). What a body that fused
## holds at the floor-10 edge is the consumer's business, not this curve's.
##
## D-SPLIT: the deliberate twin of `oracle/isekai_oracle/domain/held_cap.py`.
## Both sides assert the golden vectors in `contract/fixtures/held_cap/`
## (`test_held_cap.gd` here, `test_held_cap.py` there), so the two cannot drift.
## The word "slot" stays D-KEEP's and never names the held cap.

## Starting values, tuning, mirrored from `domain/held_cap.py`. A retune edits
## both and regenerates `contract/fixtures/held_cap/` in the same change.
const HELD_CAP_BASE := 3
const HELD_CAP_FLAT_FLOORS := 10
const HELD_CAP_STEP_FLOORS := 10


## The held cap at `deepest_floor`: HELD_CAP_BASE plus one for every started
## HELD_CAP_STEP_FLOORS past HELD_CAP_FLAT_FLOORS (a ceiling, so floor 11 gives
## four). Integer-exact: `ceili` over a float quotient, which is exact for every
## reachable floor.
##
## A floor below zero is a caller error: the game reports it and answers the base
## cap rather than crash, as `ArmedCap.for_level` does.
static func for_floor(deepest_floor: int) -> int:
	if deepest_floor < 0:
		push_error(
			"held_cap: for_floor needs a deepest floor of at least 0, got %d" % deepest_floor
		)
		return HELD_CAP_BASE
	var over := maxi(0, deepest_floor - HELD_CAP_FLAT_FLOORS)
	return HELD_CAP_BASE + ceili(over / float(HELD_CAP_STEP_FLOORS))
