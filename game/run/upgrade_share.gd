class_name UpgradeShare
extends RefCounted

## The upgrade share: what fraction of an offer's cards are upgrades (RFC 0017 S2,
## proposal D-HELDCAP, not yet in ARCHITECTURE.md). `held / cap`: linear in how
## full the body is, 0.0 with nothing held and exactly 1.0 at the cap. A body over
## its cap saturates at exactly 1.0. The linear shape is a starting value, tuning,
## for the operator's E1 report; it is not a product ruling. Never rounded to an
## integer. "At least one upgrade when one is available" is a consumer rule, not
## part of this curve. No consumer calls it yet: RFC 0017 wires it in later (A2,
## B1, A4).
##
## D-SPLIT: the deliberate twin of `oracle/isekai_oracle/domain/upgrade_share.py`.
## Both sides assert the golden vectors in `contract/fixtures/upgrade_share/`
## (`test_upgrade_share.gd` here, `test_upgrade_share.py` there), to the declared
## tolerance, so the two cannot drift. The word "slot" stays D-KEEP's.


## The share of upgrade cards for a body holding `held` of `cap`, in [0, 1].
##
## A negative `held` or a `cap` below one is a caller error. The game reports it
## and answers 1.0: a body of unknown size is treated as full, which leans the
## offer to upgrades only, the side that loses nothing. The oracle's `bool`
## refusal has no twin here: GDScript has no bool-as-int.
static func for_held(held: int, cap: int) -> float:
	if held < 0 or cap < 1:
		push_error(
			"upgrade_share: for_held needs held >= 0 and cap >= 1, got held=%d cap=%d" % [held, cap]
		)
		return 1.0
	if held > cap:
		return 1.0
	return float(held) / float(cap)
