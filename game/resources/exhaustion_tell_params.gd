class_name ExhaustionTellParams
extends Resource

## How exhaustion reads on the body before a checkpoint fires on it (RFC 0006
## B5). Display only: the checkpoints themselves are `ExhaustionParams`', and the
## tell reads them rather than declaring its own, so a retuned curve moves the
## tell with it.
##
## Placeholder hues and magnitudes, not an art answer — each is `@export`ed so
## hardening can tune them without touching the actor.

## The tint each stage pulls the body toward, blended in the checkpoint order
## over `ExhaustionParams.onset_ramp`. Catastrophe has none of its own: it still
## rolls as bodily harm (D-EXHAUST). Tune at hardening.
@export var woozy_tint: Color = Color(0.78, 0.76, 0.86, 1)
@export var steeper_odds_tint: Color = Color(0.5, 0.5, 0.54, 1)
@export var dark_energy_tint: Color = Color(0.42, 0.26, 0.52, 1)
@export var bodily_harm_tint: Color = Color(0.46, 0.34, 0.34, 1)

## The tremor's peak horizontal displacement at full exhaustion, in the same
## pixel scale as the will-hit shiver. Tune at hardening.
@export var tremor_max_px: float = 2.0

## One full side-to-side cycle of the tremor. Tune at hardening.
@export var tremor_period_ms: float = 120.0
