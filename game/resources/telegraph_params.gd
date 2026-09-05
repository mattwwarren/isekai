class_name TelegraphParams
extends Resource

## How long an enemy shows its intent before an attack resolves. A higher tier
## is a faster tell, and the tier is what an Event's `telegraph_tier` reports.

@export var tier_ms: Array[int] = [900, 650, 450]


## Out-of-range tiers clamp rather than fail: a floor may hand out a tier the
## table has not grown to yet, and the slowest tell is the safe reading.
func ms_for_tier(tier: int) -> int:
	if tier_ms.is_empty():
		return 0
	return tier_ms[clampi(tier, 0, tier_ms.size() - 1)]


func tier_count() -> int:
	return tier_ms.size()
