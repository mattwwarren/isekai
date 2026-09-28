class_name SocialParams
extends Resource

## What a broken will costs and for how long (D-SOCIAL). Kept apart from
## VerbParams for the same reason EnemyParams is: `VerbSpec`'s five columns
## describe all thirteen verbs, and a break-state duration describes four.

## The five `Actor.will_break_state` values a social verb can produce.
## Named so a typo on either side of the wire (`VerbController.enter_break_state`
## call sites vs. `EnemySquare._tick_break_state`'s match) is a compile-time name
## error instead of a silent fall-through to the default do-nothing branch.
const YIELD_STATE := "yield"
const FLEE_STATE := "flee"
const EXTRACT_STATE := "extract"
const BETRAY_STATE := "betray"
const FOLLOW_STATE := "follow"

## Soothe buys goodwill rather than spending will, at this much per success.
@export var soothe_disposition_gain: float = 0.15
## The four break durations below and `observed_by_ttl_ms` are counts of clock
## ticks (D-WALL), not wall milliseconds: `Actor` stamps and reads every one of
## them against `Arena.now_tick_of()`. The `_ms` names and values are kept, not
## rescaled — one tick is one nominal millisecond at speed 1.0
## (`TimelineClock.BASE_INTERVAL_TICKS`, 700 per action) — so they read as about
## 43 (yield), 17 (flee/extract), 21 (betray), 86 (follow) and 29 (observed)
## actions; none lands on a whole one, and none needs to.
@export var yield_duration_ms: int = 30000
## Extract runs for the same span as flee — it is the same exit, taken by a
## square that had something to give up on the way out.
@export var flee_duration_ms: int = 12000
@export var betray_duration_ms: int = 15000
@export var follow_duration_ms: int = 60000
## How friendly a square has to be before soothing it makes it come along.
@export var follow_disposition_threshold: float = 0.6
## A mark already watching you sees the lie coming, so deceive lands for less.
@export var deceive_observed_multiplier: float = 0.5
## How long one `observe` keeps revealing its target.
@export var observed_by_ttl_ms: int = 20000
## WIS defends the player against a social verb as a flat (1 - WIS/divisor).
@export var wis_divisor: float = 200.0
## An intimidated square that is still in reasonable shape gives up what it
## knows instead of running; one already below this is past negotiating.
@export var extract_hp_pct: float = 50.0
## A follower stops short rather than pressing into the body it is following —
## a square that walks into you reads as an attack, which is the opposite of
## what soothing it just bought.
@export var follow_distance_px: float = 48.0


## Which break states are a status rather than an exit: yield and follow both
## leave a body standing right there, available to act on, for as long as the
## state holds. Flee, extract and betray are bodies on their way somewhere
## else. `BreakMarker.is_still_marked()`, `TeachPrompt._is_standing_broken()`
## and `VerbTelegraphComponent._announce_break()` all gate on exactly this
## question, so it lives once here rather than as three copies of the same
## literal array.
static func is_standing_break_state(state: String) -> bool:
	return state in [YIELD_STATE, FOLLOW_STATE]


## The standing duration for a break state, looked up rather than read off
## `Actor.will_break_until_ms` — that field is a deadline on the run clock, which
## only the authority advances, so no other process can read it as a countdown
## (`Actor.is_will_broken()`). `BreakMarker` and `TeachPrompt` each keep their
## own local deadline instead, seeded from this lookup on the state's rising
## edge. Scoped to yield and follow: flee, extract and betray never reach here
## because nothing spawns a standing badge or prompt for them.
static func standing_break_duration_ms(state: String, params: SocialParams) -> int:
	match state:
		YIELD_STATE:
			return params.yield_duration_ms
		FOLLOW_STATE:
			return params.follow_duration_ms
		_:
			return 0


## The duration for any of the five break states, unlike
## `standing_break_duration_ms` above, which deliberately covers only yield
## and follow for the standing badge. Needed by a downing-cost hijack
## (D-RATCHET, #376), which has no verb call site to read a
## `social_params.<state>_duration_ms` field directly the way every existing
## `enter_break_state` call does. Extract shares flee's duration -- it is the
## same exit, taken by a square that had something to give up on the way out
## -- matching `VerbController._break_into_flight`'s own reuse of
## flee_duration_ms for both states.
static func duration_ms_for(state: String, params: SocialParams) -> int:
	match state:
		YIELD_STATE:
			return params.yield_duration_ms
		FLEE_STATE, EXTRACT_STATE:
			return params.flee_duration_ms
		BETRAY_STATE:
			return params.betray_duration_ms
		FOLLOW_STATE:
			return params.follow_duration_ms
		_:
			return 0
