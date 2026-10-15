class_name GapCurve
extends RefCounted

## The gap curve: one probability for how far ahead one side is of another
## (RFC 0012 D-GAP, B2). One curve serves perception, interaction and shaping,
## so the three never grow three private ones. A function of the difference of
## two attributes and nothing else: it reads no body and wires into no roll.
##
## D-SPLIT: the deliberate twin of `oracle/isekai_oracle/balance/gap.py`. Both
## sides assert the golden vectors in `contract/fixtures/gap_curve/`
## (`test_gap_curve.gd` here, `test_gap.py` there), so the two cannot drift.

## Attribute points per unit of the logistic's argument: a 10-point lead gives
## 0.5987. Tuning, mirrored from `balance/gap.py:22` `GAP_SCALE`; a retune edits
## both and regenerates `contract/fixtures/gap_curve/` in the same change.
const GAP_SCALE := 25.0


## How far ahead `actor` is of `opposition`, in the open interval (0, 1): the
## logistic of `(actor - opposition) / GAP_SCALE`, 0.5 when the two are equal.
## Never clamped.
##
## Exact, not merely close: `gap(a, a) == 0.5` and `gap(a, b) + gap(b, a) ==
## 1.0`. Both orderings see the same `favoured` value in [0.5, 1], since only
## the absolute lead reaches `exp`, and the losing side is `1.0 - favoured`,
## exact for a value in that range.
##
## The oracle raises on a non-finite attribute; this cannot, so it reports the
## error and answers 0.5, which keeps the sum-to-one property.
static func gap(actor: float, opposition: float) -> float:
	if not (is_finite(actor) and is_finite(opposition)):
		push_error(
			(
				"gap_curve: gap needs finite attributes, got actor=%s opposition=%s"
				% [actor, opposition]
			)
		)
		return 0.5
	var lead := actor - opposition
	var favoured := 1.0 / (1.0 + exp(-absf(lead) / GAP_SCALE))
	return favoured if lead > 0.0 else 1.0 - favoured
