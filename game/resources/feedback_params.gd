class_name FeedbackParams
extends Resource

## The numbers behind what a fight *looks* like: how hard a landed verb reads,
## how a bar draws the hit-point it just lost, and how the enemy's wind-up
## poses. Playtest round 1 could read none of it, and every one of these is a
## value that wants retuning against a person rather than a test, so they live
## in a resource an operator can edit instead of as constants in several
## different scripts. Geometry is the exception — bar rects (26x4px, 2px gap)
## are scene data on `enemy_square.tscn`/`player_actor.tscn`, matching every
## other geometry value in this repo.


## The four numbers every landed-hit profile carries regardless of channel: how
## long the freeze holds, how long and what colour the flash is, and what
## colour its damage number reads. `StrikeProfile`/`WillProfile` add only the
## motion that is theirs alone.
##
## Split into two profiles because R4 keeps the two channels apart: a strike
## whitens the body and shoves it off its mark, a social verb flashes the will
## bar and shivers in place. Neither ever reaches into the other's channel, so
## neither profile has a field the other needs. Same shape as
## `VerbParams`/`VerbSpec` beside it — the tuned numbers live in the `make()`
## calls below rather than on the profile fields, so there is one place to read
## the balance off and one place to change it.
class HitProfile:
	extends Resource

	@export var hit_stop_ms: int = 0
	@export var flash_ms: int = 0
	@export var flash_color: Color = Color.WHITE
	@export var number_color: Color = Color.WHITE

	## Shared across every subclass's `make()` so the base fields are assigned
	## in one place rather than copied into each.
	func _apply_base(
		p_hit_stop_ms: int, p_flash_ms: int, p_flash_color: Color, p_number_color: Color
	) -> void:
		hit_stop_ms = p_hit_stop_ms
		flash_ms = p_flash_ms
		flash_color = p_flash_color
		number_color = p_number_color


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
		profile._apply_base(p_hit_stop_ms, p_flash_ms, p_flash_color, p_number_color)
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
		profile._apply_base(p_hit_stop_ms, p_flash_ms, p_flash_color, p_number_color)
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

## How hard the view itself is rattled by a hit landing on the body it is
## following. Shared duration across both channels: the two magnitudes are what
## separate a strike from a social hit, and a second deadline to keep in step
## buys nothing a capture could read.
@export var camera_shake_hp_px: float = 3.0
@export var camera_shake_will_px: float = 2.0
@export var camera_shake_ms: int = 120
## A parry is the read the whole fight turns on, so its freeze is the longest
## one the game spends. Not a profile of its own: a parry produces no damage,
## no flash and no number, only the hold.
@export var parry_hit_stop_ms: int = 120
## How many numbers may be on screen at once before the oldest is recycled.
@export var pool_cap: int = 8
@export var number_drift_px: float = 16.0
@export var number_fade_ms: int = 600
@export var last_words_fade_ms: int = 400
## A rest is the one beat that reports something good, so it gets its own span
## and its own green rather than borrowing the strike profile's red.
@export var rested_text_fade_ms: int = 600
@export var rested_text_color: Color = Color("27ae60")
## A skill's fire line (#782): its name and its effects, over the body that
## fired it. Brief, since a busy exchange fires often, and a cool blue apart
## from the rested green and the strike red.
@export var skill_fire_text_fade_ms: int = 700
@export var skill_fire_text_color: Color = Color("5dade2")
## A proficiency step or an evolution (#782): rarer and worth reading, so it
## lingers longer, in gold.
@export var skill_notice_text_fade_ms: int = 1600
@export var skill_notice_text_color: Color = Color("f1c40f")
## How far apart stacked floating lines sit, so several skills firing on one
## verb, or two notices in one scan, read as separate lines: the 16 px label
## font plus 2 px.
@export var text_row_step_px: float = 18.0

## Near-black rather than black: the outline is what separates a bar from the
## arena floor behind it, and a pure black reads as a hole at this size.
@export var bar_outline_width_px: float = 1.0
@export var bar_outline_color: Color = Color("101014")
## Disposition is clamped to 1.0 after this multiplies it, so at 2.0 the will
## bar reaches full red or full green at half the disposition it used to need.
@export var will_saturation_multiplier: float = 2.0

## How long the red fill takes to drop to the HP that was just lost.
@export var hp_fill_shrink_ms: int = 150
## How long the paler segment behind it takes to follow. Deliberately much
## longer than the shrink: the gap between the two *is* the reading of how much
## a hit took, and it has to stay on screen long enough to be read.
@export var hp_ghost_catchup_ms: int = 400
@export var hp_ghost_fill_color: Color = Color("e8a29c")

## Wider than it is tall, so the wind-up reads as a body loading a swing.
@export var windup_squash_scale: Vector2 = Vector2(1.15, 0.85)
## The outline grows from nothing to this over the whole tell, so how far along
## an attack is can be read off the square itself rather than off a bar.
@export var windup_outline_max_px: float = 3.0
@export var windup_outline_color: Color = Color("c0392b")
## The last moment to dodge, as a flash. Shorter than the fastest tier's tell
## (450ms) by enough that the flash is a final warning rather than the whole
## wind-up.
@export var windup_flash_window_ms: int = 150
@export var windup_flash_color: Color = Color("ff5a3c")
## Faint on purpose: the preview says which shape is coming, and a solid one
## would compete with the body's own pose for attention.
@export var windup_preview_alpha: float = 0.3
@export var windup_arc_degrees: float = 90.0

## Three afterimages across the roll, far enough apart to read as separate
## frames rather than as a smear, each fading on its own clock so the trail
## thins out behind the body instead of vanishing all at once.
@export var dodge_afterimage_count: int = 3
@export var dodge_afterimage_interval_ms: int = 40
@export var dodge_afterimage_fade_ms: int = 200

## Where the swing reached. A separate span from `windup_arc_degrees` above on
## purpose: that one previews an enemy's incoming attack and this one reports a
## swing that already happened, so retuning either must not drag the other with
## it. Alpha is shared by both tints — the arc is a trace over the fight, not a
## shape in it.
@export var strike_arc_radius_px: float = 48.0
@export var strike_arc_degrees: float = 90.0
@export var strike_arc_alpha: float = 0.6
@export var strike_arc_color: Color = Color.WHITE
@export var strike_arc_landed_color: Color = Color("c0392b")
## How long the arc stays drawn. A presentation span of its own since D-WINDOW
## took `window_ms` off `VerbSpec`, where this number used to be read from.
@export var strike_arc_duration_ms: int = 120

## One colour per social verb, so which of the four was pressed is legible from
## the shape alone. Hex spelled out for the same reason the profiles above are:
## a resource that reaches into a node class for a default buys an untested
## load-order dependency to save one literal.
##
## Named for the verb rather than for either shape that draws it: the ring, the
## radial wedge and the mana-gate flash are three readings of the same press,
## and a player who has learned that purple means deceive has learned it once.
## They landed as two identical sets — `*_ring_color` from the ring pass and
## `social_wedge_*_color` from the wedge pass — which is one retune away from a
## ring and a wedge disagreeing about what deceive looks like.
@export var social_persuade_color: Color = Color("2e86de")
@export var social_intimidate_color: Color = Color("c0392b")
@export var social_deceive_color: Color = Color("8e44ad")
@export var social_soothe_color: Color = Color("27ae60")
## How long each verb's ring stays drawn, per verb for the same legibility the
## colours buy. Presentation only: these were the verbs' `window_ms` until
## D-WINDOW removed that column, and they keep its values.
@export var social_persuade_ring_ms: int = 500
@export var social_intimidate_ring_ms: int = 400
@export var social_deceive_ring_ms: int = 600
@export var social_soothe_ring_ms: int = 700

## What a break costs to read. The banner is an announcement and gets a span of
## its own — long enough to read a name and a state, short enough that a second
## break lands on a clear screen. The marker has no span at all: it lives
## exactly as long as the break state does, so its only number is its size.
## Both draw in the breaking verb's own `social_color()` rather than in a colour
## of their own — a player who has learned that purple means deceive has
## learned it once.
@export var break_banner_fade_ms: int = 2000
@export var break_marker_radius_px: float = 5.0
## The one break with no verb to borrow a colour from: the downing-cost hijack
## (D-RATCHET, #863). An orange apart from the four verb colours, white and the
## body, so a hijacked body's badge and banner read as neither a verb nor the
## fallback.
@export var hijack_color: Color = Color("e67e22")

## Observe's acknowledgement, deliberately far shorter than the 20s reveal it
## announces — the ring says the mark landed, the line says what it bought. The
## warm tone is `AttentionLine.LINE_COLOR`'s, spelled out here rather than
## referenced, for visual cohesion with the line it precedes.
@export var eye_ring_duration_ms: int = 300
@export var eye_ring_radius_px: float = 14.0
@export var eye_ring_color: Color = Color(0.9, 0.85, 0.3, 0.85)

## Long enough to notice, short enough that a player mashing a refused verb sees
## four flashes rather than one continuous glow.
@export var mana_gate_flash_ms: int = 100

## The social radial's four wedges. Geometry only — the wedge draws its verb in
## the shared `social_*_color` above rather than in a set of its own.
## Close enough to the body that the menu reads as belonging to it rather than
## as an overlay parked on the floor.
@export var social_wedge_radius_px: float = 40.0
## What an unaimed wedge draws at. The aimed one draws opaque, and the gap
## between the two is the whole selection reading.
@export var social_wedge_dim_alpha: float = 0.55


## Inner Resource defaults are not guaranteed to survive a deep duplicate in an
## exported client. Keep the canonical values in factories and repair a missing
## profile at the owner boundary, so a shipped build cannot reach hit feedback
## with a nil strike/will profile.
static func default_strike_profile() -> StrikeProfile:
	return StrikeProfile.make(60, 100, Color.WHITE, Color("c0392b"), 6.0, 80, 160)


static func default_will_profile() -> WillProfile:
	return WillProfile.make(30, 60, Color("2e86de"), Color("2e86de"), 4.0, 2, 120)


func ensure_profiles() -> void:
	if strike == null:
		strike = default_strike_profile()
	if will == null:
		will = default_will_profile()


## The colour for one of the four social verbs, so every shape that draws one —
## the ring, the radial wedge, the mana-gate flash — asks for a verb rather
## than carrying its own map from verb name to field. Matched against
## `SocialVerbs` rather than re-spelled here — see that file for why.
##
## White for anything else, which no caller should reach: all three ask only for
## the four verbs in `VerbController.SOCIAL_VERBS`. Not for a hijack: a break
## with no verb asks `break_color`, which has a colour of its own for it.
func social_color(verb: String) -> Color:
	match verb:
		SocialVerbs.PERSUADE:
			return social_persuade_color
		SocialVerbs.INTIMIDATE:
			return social_intimidate_color
		SocialVerbs.DECEIVE:
			return social_deceive_color
		SocialVerbs.SOOTHE:
			return social_soothe_color
		_:
			return Color.WHITE


## The colour a break draws its banner and badge in: the hijack's own for
## `SocialParams.CAUSE_HIJACK`, otherwise the breaking verb's `social_color`.
func break_color(cause: String, verb: String) -> Color:
	if cause == SocialParams.CAUSE_HIJACK:
		return hijack_color
	return social_color(verb)


## The ring span for one of the four social verbs, matched the same way
## `social_color` is. Zero for anything else, which draws no ring at all.
func social_ring_duration_ms(verb: String) -> int:
	match verb:
		SocialVerbs.PERSUADE:
			return social_persuade_ring_ms
		SocialVerbs.INTIMIDATE:
			return social_intimidate_ring_ms
		SocialVerbs.DECEIVE:
			return social_deceive_ring_ms
		SocialVerbs.SOOTHE:
			return social_soothe_ring_ms
		_:
			return 0
