class_name FeedbackParams
extends Resource

## How hard a landed verb reads. Split into two profiles because R4 keeps the
## two channels apart: a strike whitens the body and shoves it off its mark, a
## social verb flashes the will bar and shivers in place. Neither ever reaches
## into the other's channel, so neither profile has a field the other needs.
##
## Same shape as `VerbParams`/`VerbSpec` beside it — the tuned numbers live in
## the `make()` calls below rather than on the profile fields, so there is one
## place to read the balance off and one place to change it.


## The four numbers every landed-hit profile carries regardless of channel: how
## long the freeze holds, how long and what colour the flash is, and what
## colour its damage number reads. `StrikeProfile`/`WillProfile` add only the
## motion that is theirs alone.
class HitProfile:
	extends Resource

	@export var hit_stop_ms: int = 0
	@export var flash_ms: int = 0
	@export var flash_color: Color = Color.WHITE
	@export var number_color: Color = Color.WHITE


class StrikeProfile:
	extends HitProfile

	@export var knockback_px: float = 0.0
	@export var knockback_out_ms: int = 0
	@export var knockback_back_ms: int = 0

	static func make(
		p_hit_stop_ms: int,
		p_flash_ms: int,
		p_flash_color: Color,
		p_number_color: Color,
		p_knockback_px: float,
		p_knockback_out_ms: int,
		p_knockback_back_ms: int
	) -> StrikeProfile:
		var profile := StrikeProfile.new()
		profile.hit_stop_ms = p_hit_stop_ms
		profile.flash_ms = p_flash_ms
		profile.flash_color = p_flash_color
		profile.number_color = p_number_color
		profile.knockback_px = p_knockback_px
		profile.knockback_out_ms = p_knockback_out_ms
		profile.knockback_back_ms = p_knockback_back_ms
		return profile


class WillProfile:
	extends HitProfile

	@export var shiver_px: float = 0.0
	@export var shiver_oscillations: int = 0
	@export var shiver_duration_ms: int = 0

	static func make(
		p_hit_stop_ms: int,
		p_flash_ms: int,
		p_flash_color: Color,
		p_number_color: Color,
		p_shiver_px: float,
		p_shiver_oscillations: int,
		p_shiver_duration_ms: int
	) -> WillProfile:
		var profile := WillProfile.new()
		profile.hit_stop_ms = p_hit_stop_ms
		profile.flash_ms = p_flash_ms
		profile.flash_color = p_flash_color
		profile.number_color = p_number_color
		profile.shiver_px = p_shiver_px
		profile.shiver_oscillations = p_shiver_oscillations
		profile.shiver_duration_ms = p_shiver_duration_ms
		return profile


## Hex spelled out rather than referenced off `Actor.WILL_BAR_FILL_COLOR`: a
## resource that reaches into a node class for a default buys an untested
## load-order dependency to save one literal.
@export
var strike: StrikeProfile = StrikeProfile.make(60, 100, Color.WHITE, Color("c0392b"), 6.0, 80, 160)
@export
var will: WillProfile = WillProfile.make(30, 60, Color("2e86de"), Color("2e86de"), 4.0, 2, 120)
## A parry is the read the whole fight turns on, so its freeze is the longest
## one the game spends. Not a profile of its own: a parry produces no damage,
## no flash and no number, only the hold.
@export var parry_hit_stop_ms: int = 120
## How many numbers may be on screen at once before the oldest is recycled.
@export var pool_cap: int = 8
@export var number_drift_px: float = 16.0
@export var number_fade_ms: int = 600
