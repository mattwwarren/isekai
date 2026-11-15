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

## What emptied the will, as `Actor.will_break_cause` carries it. "" means a
## social verb, named by `last_social_verb`; this is the one cause with no verb,
## the downing-cost hijack (D-RATCHET), which ARCHITECTURE.md gives no verb.
const CAUSE_HIJACK := "hijack"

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
## else. `Actor.is_standing_break_active()` (which `BreakMarker` and
## `TeachPrompt` read) and `VerbTelegraphComponent._announce_break()` both gate
## on exactly this question, so it lives once here rather than as copies of
## the same literal array.
static func is_standing_break_state(state: String) -> bool:
	return state in [YIELD_STATE, FOLLOW_STATE]


## The duration for any of the five break states. Needed by a downing-cost
## hijack (D-RATCHET, #376), which has no verb call site to read a
## `social_params.<state>_duration_ms` field directly the way every existing
## `enter_break_state` call does. Extract shares flee's duration -- it is the
## same exit, taken by a square that had something to give up on the way out
## -- matching `SocialResolution._break_into_flight`'s own reuse of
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


## What a broken player's own status line says its body is doing, one phrase per
## break state (#863). Extract reads as flee, as its banner does: it is the same
## exit. Kept here rather than on `BreakStatus` so the telegraph component in
## `actors/` never reaches into a `ui/` class for its copy.
static func state_phrase(state: String) -> String:
	match state:
		YIELD_STATE:
			return "standing still"
		FLEE_STATE, EXTRACT_STATE:
			return "fleeing"
		BETRAY_STATE:
			return "turning on the nearest enemy"
		FOLLOW_STATE:
			return "following"
		_:
			return "being driven"


## Why the body is not the player's: the hijack names the downing, a verb names
## itself, and a break seeded with neither still says something rather than
## leaving the line blank.
static func cause_phrase(cause: String, verb: String) -> String:
	if cause == CAUSE_HIJACK:
		return "your will ran out when you went down"
	if not verb.is_empty():
		return "%s broke your will" % verb
	return "your will broke"


## The break banner's own line for a cause that has one, else "". Only the
## hijack has one: a verb break's banner names the body and its state.
static func banner_text(cause: String) -> String:
	if cause == CAUSE_HIJACK:
		return "You are no longer in control"
	return ""


## Whole turns left before `until_tick`, rounded up, so a part-turn still reads
## as one (D-WALL: the clock only moves on decisions, so turns, never seconds).
## Both operands are `int`, and an integer division would make `ceili` a no-op,
## so they are divided as floats. An interval below one tick reads as one.
static func turns_left(until_tick: int, now_tick: int, interval: int) -> int:
	return ceili(float(maxi(until_tick - now_tick, 0)) / float(maxi(interval, 1)))
