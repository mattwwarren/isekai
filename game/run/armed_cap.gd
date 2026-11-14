class_name ArmedCap
extends RefCounted

## The armed cap: how many skills a body may have armed, a fixed curve on run
## level (RFC 0016 S1, proposal D-ARMCAP, not yet in ARCHITECTURE.md). A pure
## function of the level and nothing else. No consumer calls it yet: RFC 0016
## wires it in later (A1, B1, B2).
##
## D-SPLIT: the deliberate twin of `oracle/isekai_oracle/domain/armed_cap.py`.
## Both sides assert the golden vectors in `contract/fixtures/armed_cap/`
## (`test_armed_cap.gd` here, `test_armed_cap.py` there), so the two cannot drift.
## The word "slot" stays D-KEEP's and never names the armed count.

## Starting values, tuning, mirrored from `domain/armed_cap.py`. A retune edits
## both and regenerates `contract/fixtures/armed_cap/` in the same change.
const BASE := 2
const STEP := 5


## The armed cap at `level`: BASE plus one for every full STEP levels past the
## first. Integer-exact: `floori` over a float quotient, which is exact for every
## reachable level (the vectors run to 1000 and the test to 200).
##
## A level below one is a caller error. The game reports it and answers the
## level-one cap, as `GapCurve.gap` answers its neutral value rather than crash.
static func for_level(level: int) -> int:
	if level < 1:
		push_error("armed_cap: for_level needs a level of at least 1, got %d" % level)
		return BASE
	return BASE + floori((level - 1) / float(STEP))
