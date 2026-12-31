class_name Actor
extends GuardedBody

## Everything a verb can read or write about a body. Will and disposition were
## replicated but inert through B1; B2 is where they start moving — will is the
## bar a social verb empties, and disposition is both how hard that is and what
## the square becomes once it breaks (D-SOCIAL).

## `take_damage` removed `amount` HP: what the body had, never the overkill. `emptied`
## is the blow that took it from standing to zero. No Event carries what a blow really
## took, so this and `strike_dealt` are how the bot report learns it (RFC 0021 T1).
signal hp_lost(amount: float, emptied: bool)
## This body's strike reached `target` and is about to deal `damage`, before the target's
## remaining HP clamps it. `power` is the blow's own, `blocked` a guard softening it.
signal strike_dealt(target: Actor, damage: float, power: float, blocked: bool, damage_type: String)

## Placeholder fills until the art pass. Disposition is already replicated and
## already drives `target_kind`, so the square's colour is a reading of state
## rather than decoration: a body that turns friendly under a social verb has
## to stop looking like a threat.
const COLOR_HOSTILE := Color(0.72, 0.24, 0.28, 1)
const COLOR_NEUTRAL := Color(0.55, 0.55, 0.58, 1)
const COLOR_FRIENDLY := Color(0.3, 0.65, 0.35, 1)
## Nothing overrode a bar's colours before B2, so all of them drew in the
## default theme and three different readings looked like the same bar three
## times. HP is a fixed pair; the will bar's fill is recomputed every frame
## because disposition tints it.
const HP_BAR_FILL_COLOR := Color("c0392b")
const HP_BAR_TRACK_COLOR := Color("3a1f1f")
const WILL_BAR_FILL_COLOR := Color("2e86de")
const WILL_BAR_TRACK_COLOR := Color("1f2a3a")
const WILL_BAR_FRIENDLY_COLOR := Color("27ae60")
const WILL_BAR_HOSTILE_COLOR := Color("c0392b")
## The contract's `target_kind` band names — the sole values `disposition_kind()`
## returns, so every comparison against it spells the same constant rather than
## its own copy of the literal.
const DISPOSITION_HOSTILE := "hostile"
const DISPOSITION_NEUTRAL := "neutral"
const DISPOSITION_FRIENDLY := "friendly"

@export var hp := 100.0
@export var hp_max := 100.0
@export var will := 100.0
@export var will_max := 100.0
## Below -0.3 reads as hostile, above 0.3 as friendly, between as neutral.
@export var disposition := 0.0
## What this body is attending to, as an actor id. Replicated so an observer's
## own client can draw the reveal without asking the server for it each frame.
@export var attention_id := ""
## What intimidate or persuade can extract: whole rumor objects from the floor's
## own pool (`contract/schema/rumor.json`), not lines of dialogue — a rumor is
## the seam for a shared world (D-SCOPE), so what moves between bodies is the
## document. Empty is the common case; a floor stocks these.
@export var rumors: Array[Dictionary] = []
## The floor persona this body embodies, or empty for an anonymous one. What
## lets the oracle map a death back to the persona it has to replace (C4) —
## `Arena` mints this body's `actor_id` as `npc:<persona_id>` from it.
@export var persona_id := ""
@export var persona_name := ""
## The line this body has to say for itself, copied verbatim off the floor's
## persona (D-FLOOR). Empty for every anonymous body, which is most of them.
@export var persona_text := ""
@export
var feedback_params: FeedbackParams = preload("res://resources/defaults/feedback_params.tres")
## What the downed panel's options cost and how often they land (D-DOWNED). Kept
## on `Actor`, where the downed state itself lives; only a player is ever downed
## (D-BRAVEST), so only a `PlayerActor` reads it.
@export var downed_panel_params: DownedPanelParams = preload(
	"res://resources/defaults/downed_panel_params.tres"
)
## How often this body acts on the timeline clock (D-SPEED): 2.0 acts twice for
## every action of a body at 1.0. A body stays at 1.0 unless its spawn supplies a
## speed (RFC 0021 B1). Only a positive finite value is kept: anything else is refused
## with a `push_error` and reads as 1.0, so no body can ever get a zero or endless
## interval on the clock.
@export var speed := 1.0:
	set(value):
		if not is_finite(value) or value <= 0.0:
			push_error("actor: speed %s is not a positive finite number, using 1.0" % value)
			value = 1.0
		speed = value

var actor_id := ""
var height_layer := HeightLayer.GROUND
var owner_peer_id := 1
var cooldowns: Dictionary = {}
## The tick this body is next due on the timeline clock (D-CLOCK). Authority-owned
## runtime state, never spawn data, and it only ever moves forward.
var next_at := 0
## Observer actor id -> deadline on the run clock (D-WALL: a tick, despite the
## field's shared `_ms` sibling names). Stamped only on the authority, which is
## the only process that advances the clock; the field and the clock
## (`TurnBasedCombat.current_tick`) both replicate, so every peer reads it the
## same way through `is_observed_by` below — the observing client's own reveal
## (`AttentionLine`) included.
var observed_by: Dictionary = {}
## The one attribute store (D-ATTR, RFC 0012 B2): the refresh frame's six
## absolute values, written only on the authority and replicated wherever this
## body's scene lists it. Reassigned, never edited in place, and read only
## through `ActorAttributes`, where a missing key reads neutral: a floor block
## that omits a key leaves a partial store, so `is_empty()` and `size()` never
## mean "the oracle has spoken".
var attributes: Dictionary = {}
## The timed `attr.*` and `resource.*` modifiers live on this body (RFC 0012 B6),
## each `{skill, effect, target, delta, until_turn}`, in the order they were
## applied. Written only on the authority, through `StatModifiers`, which expires
## them against `turns_taken`; reassigned, never edited in place; replicated
## wherever this body's scene lists it (the player's does). An attribute entry
## leaves `attributes` alone and is read through `ActorAttributes.effective`;
## `until_turn` means something only on the authority, where `turns_taken` lives.
var stat_modifiers: Array = []
## This body's signed per-type resistance (RFC 0012 D-TYPE, B3): damage type
## (`heat`, `chill`, `shock`, ...) -> a fraction, written only on the authority
## from its floor document's spawn or boss block (`ActorAttributes.
## apply_spawn_block`) and replicated wherever this body's scene lists it (the
## hostile scene does). Reassigned, never edited in place; a type the map does
## not hold reads 0, so `{}` resists nothing. B4 (#700) is its first reader.
var resist: Dictionary = {}
## "", or one of yield/flee/extract/betray/follow — which decision emptying this
## body's will turned into.
var will_break_state := ""
var will_break_until_ms := 0
## What emptied the will: "" for a social verb (named by `last_social_verb`), or
## `SocialParams.CAUSE_HIJACK` for a downing-cost hijack, which has no verb.
## Written by the authority with the break and replicated on the player scene,
## so every peer's badge and the local status line read the same cause (D-AUTH).
## A later verb restamps `last_social_verb`, so a hijack cannot be read off it.
var will_break_cause := ""
## Open while a yielded square is willing to talk. A stub in B2: nothing reads
## it yet beyond the tests pinning that it opens on yield and closes with it.
var dialogue_affordance_open := false

## Where the last landed blow came from, replicated the same way `attention_id`/
## `observed_by` already are — the only thing that reads it is the knockback
## lurch, which needs a direction and nothing else. `last_parry_at_ms` is the
## same idea for the one feedback trigger that leaves no mark on hp or will —
## a parry takes no damage, so there is no drop for the component to diff.
var last_hit_from_position := Vector2.ZERO
var last_parry_at_ms := 0
## Who landed the killing blow, stamped by `take_damage` for the arena to report
## up the link. Meaningful only once this body is down or dead.
var last_killer_id := ""
## What that killing blow measured (RFC 0013 B2, D-OVERKILL): its overkill, verb
## and damage type, stamped by `take_damage` at the same edge. The authority's
## alone (D-AUTH): in no scene's replication config, never computed on a remote
## client, and null until this body is down or dead. A player's is the downing
## blow, kept until its death reports it and cleared at a co-op rebirth.
var killing_blow: KillingBlow = null
## D-DOWNED: emptied HP downs a player rather than killing it. Only ever set on
## a `PlayerActor` (D-BRAVEST: every other body dies at the blow); the field
## stays on `Actor` because the scene replication configs of all three body
## scenes list it. `is_downed` replicates everywhere; `downed_by` replicates on
## change on the player body only, so a client's panel can tell whether a living
## downer remains for aggress (RFC 0015 D2). It is still written only on the
## authority and read-only on a client, as `last_killer_id` above is.
var is_downed := false
var downed_by := ""
## D-ORDER (#262): set when this body's own call-out found no ember to pay for
## it, and cleared when a living ally answers it on their turn or the body's own
## later call-out lands. Replicates beside `is_downed`: a living ally's client
## needs to see the open ask to offer the answer.
var awaiting_call_out := false
## Mirrors `RunState.downing_count(actor_id)` at the moment this body was last
## downed (D-RATCHET, RFC 0007 B4). Replicated beside `is_downed`, like
## `awaiting_call_out`, rather than read off `RunState` on the client: that
## node's own count only reaches a joining or reconnecting peer on a floor
## transition, so a downing between transitions would otherwise read stale on
## every peer but the authority. Reset with `is_downed` at rebirth.
var downing_ordinal := 0
## Replicated edge that tells every peer when a persona's death line should be
## shown. Anonymous bodies leave it at zero and never display a line.
var death_words_stamp_at_ms := 0
## Frame-time accumulator for the short non-player death fade. It is shared by
## the alpha calculation and Arena's cleanup sweep so capture mode and real time
## agree on when the body disappears.
var death_fade_elapsed_ms := 0.0
## The authority's verdict that this body dissolves to mist (RFC 0013 B3,
## D-OVERKILL), stamped by `GameOverFlow.handle_death` at the killing blow and
## replicated so every drawing peer plays it; the overkill it was decided from
## is not (D-AUTH). Presentation only: it lengthens the fade and nothing else.
var dissolves_to_mist := false

## The verb-telegraphy breadcrumbs, replicated for the same reason
## `last_hit_from_position` is: the visuals are drawn on every peer, and a verb
## resolves on exactly one of them. `VerbTelegraphComponent` diffs these in its
## own `_process` rather than being told a verb landed, which is the only shape
## that works across a process boundary.
##
## Dodge and strike are the acting body's own; the social three are stamped on
## the body that was *talked at*, matching where every other receiving-end
## channel lives.
var last_dodge_at_ms := 0
var last_strike_at_ms := 0
var last_strike_direction := Vector2.ZERO
var last_strike_landed := false
var last_social_at_ms := 0
var last_social_verb := ""
var last_social_outcome := ""
var last_social_from_position := Vector2.ZERO
## What the last break took out of this body's pocket, as the rumor's own text.
## On the *target* like the four above it and for the same reason: the banner
## that reads it is drawn by the target's own `VerbTelegraphComponent`, not by
## the interrogator's. Empty for every break that extracted nothing, which is
## most of them.
var last_extracted_rumor_text := ""

## The one breadcrumb a *refused* verb leaves. Stamped on the body that pressed
## the verb rather than on a target, because a refusal never reaches one — and
## replicated for the same reason the four above are: the mana bar that has to
## answer for the press is drawn on every peer, and the roll that refused it ran
## on exactly one of them.
##
## Since B4 this marks a *failed red roll*, not an outright refusal: in combat
## an unaffordable verb is rolled for rather than gated, so what the bar has to
## explain is a roll that missed. `last_mana_gate_fail_pool` names the pool that
## was short ("body" or "mana", RFC 0018 H4), so each peer flashes that pool's hue.
var last_mana_gate_fail_at_ms := 0
var last_mana_gate_fail_pool := ""

## The backlash this body is currently labouring under, or empty (D-BACKLASH).
## `active_backlash_data` carries the canned document itself plus, for a panel
## shuffle, the seeded verb permutation built when it landed — so a peer reads
## the same mapping the authority applied rather than re-deriving one.
## Replicated for the same reason `will_break_state`/`will_break_until_ms` are:
## the deadline is written on exactly one process and read on all of them.
##
## One deadline, in this body's own turns (D-BACKLASH): the backlash ends once
## `turns_taken` reaches `active_backlash_until_turn`, whatever anyone else did
## meanwhile, and there is no wall-clock fallback. An action the clock does not
## count, taken off it by a real-time state machine, lowers the deadline by one
## instead (`BacklashRemap.spend_off_clock_turn`).
var active_backlash_id := ""
var active_backlash_op := ""
var active_backlash_data: Dictionary = {}
var active_backlash_until_turn := 0
## How many actions this body has taken on the timeline clock — one per
## `TimelineClock.advance`, in a fight or out of one. Authority-owned and
## run-scoped; a backlash counts down in it. Stamped on every Event this body
## resolves as `actor_turn`, which is what a motif's gap and span count.
var turns_taken := 0
## How many decisions this body has resolved — one per `TurnBasedCombat.TURN_ACTIONS`
## verb through `VerbController`, refused or not, with or without an `Arena`.
## What a cooldown counts (D-COOLDOWN): `cooldowns` holds the value this reaches
## when each verb is ready again. Unlike `turns_taken` it moves without a clock,
## so a bare fixture and a real-time body gate the same way.
var turn_count := 0

## When this body last rested at a checkpoint (#143). Only `PlayerActor` ever
## writes it — nothing else rests — and it is replicated for the same reason the
## breadcrumbs above are: the rest resolves on the authority and the beat it
## plays is drawn on every peer.
var last_rest_at_ms := 0

## What a granted skill did to this verb, replicated for the same reason every
## breadcrumb above is: a skill folds on the authority and nothing else, and
## whatever draws it draws on every peer.
##
## `skill_fire_seq` counts every skill whose effects applied on this body, one
## per skill rather than one per verb, and never resets for the body's life.
## `recent_skill_fires` holds the last `EffectInterpreter.FIRE_RING_SIZE` of
## those skill ids, oldest first. Both are stamped by `EffectInterpreter.
## stamp_applied` when `VerbController._resolve` reaches `_apply`, so a refused
## verb stamps nothing (#782). A counter rather than a timestamp, so a second
## fire inside the same millisecond is still a change a peer can diff; a ring
## rather than one id, so several skills on one verb, or several resolutions
## between two sync ticks, all reach the peer. Both ride one synchronizer, so
## they arrive together.
##
## The mana-gate pair is deliberately named apart from `last_mana_gate_fail_*`
## above, which is pool-keyed (it names the pool that was short) and scoped to the
## four social verbs. This pair is skill-keyed and answers a different question:
## not "was the pool too empty for this verb" but "was it too empty for this verb *plus* this
## specific skill's own cost, on top of the skills already paid before it". It refuses
## that skill's fire and every later skill's (RFC 0016 B1's running tally) and
## lets the verb resolve unchanged, so the id names the first unpayable skill.
var skill_fire_seq := 0
var recent_skill_fires := PackedStringArray()
var last_skill_mana_gate_fail_at_ms := 0
var last_skill_mana_gate_fail_id := ""

## The last thing the clash did to this body (RFC 0020 B4), stamped by `Clash` on the
## authority and drawn on every peer: x counts the marks and never resets, y is the
## index into `Clash.MARKS`. One value, so the count and the mark arrive together. Two
## marks between two sync ticks show only the last.
var clash_mark := Vector2i.ZERO

## How many panel options this body has resolved, ever: the key of the next one's
## seeded roll (`"<actor>|downed|<n>"`), so a replay draws the same outcomes in the
## same order. Authority-only: the seeded roll key never leaves the authority.
var _downed_panel_attempts := 0
## Ceiling spent on the downed panel since the last meditation or respawn
## (D-DOWNED, D-MEDITATE, D-DEATH, RFC 0007 B1): the running total
## `Meditation.try_meditate` and `GameOverFlow._respawn_player_after_death` hand
## back through `_restore_downed_ceiling`. Kept apart from the
## scar's own permanent cut to `hp_max` (`RunState.apply_to_player`) and the
## vitals bonus (`PlayerActor.apply_vitals`) so a restore undoes exactly the
## panel's own spend and nothing else — the same "independent writer"
## discipline `hp_max` already keeps between those two. Authority-only, like
## `_downed_panel_attempts` above.
var _downed_ceiling_spent := 0.0
## Whether the death in flight was a let go rather than nothing left, which is
## all the run's end needs to say why it ended. Authority-only.
var _pending_death_was_let_go := false
var _will_bar_fill: StyleBoxFlat = null
## The mana bar's track, kept so the refusal flash has a box to write (RFC 0018 H4). The fill is
## already the pool hue, so the flash lights the track instead.
var _mana_bar_track: StyleBoxFlat = null
## Where each half of the HP display was when the current hit landed, what it is
## heading for, and when it started. Two `from`s rather than one because the
## fill and the ghost run the same interpolation over different spans, and a
## second hit mid-animation has to pick each of them up where it actually is.
var _hp_fill_from_percent := 0.0
var _hp_ghost_from_percent := 0.0
var _hp_anim_to_percent := 0.0
var _hp_anim_started_ms := 0
var _hp_last_seen_percent := 0.0

@onready var movement_component: MovementComponent = $MovementComponent
@onready var mana_component: ManaComponent = $ManaComponent
@onready var body_component: BodyComponent = $BodyComponent
@onready var exhaustion_component: ExhaustionComponent = $ExhaustionComponent
@onready var verb_controller: VerbController = $VerbController
@onready var verb_momentum_component: VerbMomentumComponent = $VerbMomentumComponent
@onready var opening_component: OpeningComponent = $OpeningComponent
@onready var hit_feedback_component: HitFeedbackComponent = $HitFeedbackComponent
@onready var verb_telegraph_component: VerbTelegraphComponent = $VerbTelegraphComponent

@onready var _body: ColorRect = $VisualOffset/Body
@onready var _mana_bar: ProgressBar = $ManaBar
@onready var _hp_bar: ProgressBar = $HpBar
@onready var _hp_bar_ghost: ProgressBar = $HpBarGhost
@onready var _will_bar: ProgressBar = $WillBar
@onready var _body_rest_position: Vector2 = _body.position


## An Event's `actor` must be a non-empty string, so a body that reached the
## tree without an id gets a stable one rather than emitting an invalid Event.
func _ready() -> void:
	if actor_id.is_empty():
		actor_id = "actor:%d" % get_instance_id()
	feedback_params = feedback_params.duplicate(true)
	feedback_params.ensure_profiles()
	downed_panel_params = downed_panel_params.duplicate()
	# Actors get their own collision bit so a dodge can drop body-to-body
	# collision without also dropping collision with the room walls.
	collision_layer = PhysicsLayers.ACTOR
	collision_mask = PhysicsLayers.ACTOR_AND_WALL
	# Top-down (D-MOVE): no side of a body is a floor. Grounded mode treats a body
	# below as a moving platform and one above as a ceiling that hands on its
	# velocity, so one actor's step moves another (#1333).
	motion_mode = MOTION_MODE_FLOATING
	# Slide at any angle, as before; floating's default stops inside 15 degrees.
	wall_min_slide_angle = 0.0
	# Starting the animation already settled on the HP the body spawned with,
	# so a square that opens on less than full HP does not play a hit it never
	# took on its first frame.
	_hp_last_seen_percent = hp_percent()
	_hp_fill_from_percent = _hp_last_seen_percent
	_hp_ghost_from_percent = _hp_last_seen_percent
	_hp_anim_to_percent = _hp_last_seen_percent
	_style_bars()


## Deliberately `_process`, not `_physics_process`: what a square looks like is
## every peer's business, but only the authority is allowed to tick the
## gameplay state underneath it (D-AUTH). Splitting them means a remote body
## still draws its replicated disposition, height and mana correctly.
func _process(delta: float) -> void:
	_advance_death_fade(delta)
	_update_body_visual()
	_update_bars()


## Non-player bodies fade before Arena frees them, a mist body over the longer
## dissolve. Players override this with zero because their corpse remains
## visible through the death beat.
func death_fade_ms() -> float:
	if dissolves_to_mist:
		return float(GameOverFlow.MIST_DISSOLVE_MS)
	return float(GameOverFlow.NPC_DEATH_FADE_MS)


func _advance_death_fade(delta: float) -> void:
	var span := death_fade_ms()
	if hp > 0.0 or span <= 0.0:
		death_fade_elapsed_ms = 0.0
		modulate.a = 1.0
		return
	# A client sees only the replicated hp drop, never the authority's death
	# edge, so it releases the corpse here, on the first frame it is dead.
	_release_corpse_collision()
	death_fade_elapsed_ms += delta * 1000.0
	modulate.a = 1.0 - clampf(death_fade_elapsed_ms / span, 0.0, 1.0)


## The three disposition bands, as fills. Overridden by anything whose colour
## is an identity rather than a reading.
func body_color() -> Color:
	match disposition_kind():
		DISPOSITION_HOSTILE:
			return COLOR_HOSTILE
		DISPOSITION_FRIENDLY:
			return COLOR_FRIENDLY
		_:
			return COLOR_NEUTRAL


## False for every body but the enemy square mid windup-flash. `body_color()`
## there returns a momentary alarm colour, not a standing reading, so it must
## win outright over the exhaustion tell the same way the player's identity
## override wins over disposition — blending would read as a diluted warning
## instead of an urgent one.
func _tell_overridden_by_body_color() -> bool:
	return false


func hp_percent() -> float:
	if hp_max <= 0.0:
		return 0.0
	return hp / hp_max * 100.0


func will_percent() -> float:
	if will_max <= 0.0:
		return 0.0
	return will / will_max * 100.0


## The contract's `target_kind`, read off disposition. "none" is the caller's
## answer for a verb with no target, not a disposition band.
func disposition_kind() -> String:
	if disposition < -0.3:
		return DISPOSITION_HOSTILE
	if disposition > 0.3:
		return DISPOSITION_FRIENDLY
	return DISPOSITION_NEUTRAL


## Reach beyond touching. B1 measured origin to origin, which meant a 48px
## strike range only ever landed while two 24px squares were pressed together —
## so every range in the verb table is now the gap between two edges, and
## overlapping bodies read as touching rather than as a negative distance.
func edge_distance_to(other: Actor) -> float:
	if other == null:
		return 0.0
	var origin_gap := global_position.distance_to(other.global_position)
	return maxf(0.0, origin_gap - half_extent() - other.half_extent())


## Whether `id`'s mark on this body is still ahead of the run clock. Exact on the
## authority (e.g. deceive's observed check); on any other peer it reads the
## replicated deadline against the replicated tick, which moves only when a
## decision commits, so a reveal there can outlast its deadline until the next
## commit, never end before it. See `observed_by` above.
func is_observed_by(id: String) -> bool:
	return int(observed_by.get(id, 0)) > Arena.now_tick_of(self)


## Stamps a deadline on the run clock, `ttl_ms` ticks out (`SocialParams`).
func mark_observed_by(id: String, ttl_ms: int) -> void:
	observed_by[id] = Arena.now_tick_of(self) + ttl_ms


## What "paying attention to" costs beyond the field itself — plain for most
## bodies. A subtype whose attention also drives other state (EnemySquare's
## `attack_target`) overrides this so `SocialResolution._focus()` never has to know which kind
## of `Actor` it is aiming.
func set_attention(on: Actor) -> void:
	attention_id = "" if on == null else on.actor_id


## Compares `will_break_until_ms` against the run clock (D-WALL), which only the
## authority advances — so it is exact on the authority, where
## `VerbController._tick_break_expiry` acts on it. Both the deadline and the
## clock replicate, so any other peer reads the same answer, at most one commit
## late.
func is_will_broken() -> bool:
	return not will_break_state.is_empty() and Arena.now_tick_of(self) < will_break_until_ms


## `is_will_broken()` narrowed to the standing states (yield/follow) that
## `BreakMarker` badges and `TeachPrompt` offers a lesson on: the same tick
## comparison against the body's own `will_break_until_ms`, with no deadline
## taken from the caller. The whole gate for both — neither keeps a countdown of
## its own.
func is_standing_break_active() -> bool:
	return (
		Arena.now_tick_of(self) < will_break_until_ms
		and SocialParams.is_standing_break_state(will_break_state)
	)


## A break is not a death: will comes back full and the square spends the
## duration doing whatever the verb that emptied it decided. `duration_ms` is a
## count of clock ticks (`SocialParams`). `cause` is "" for a verb, so a verb's
## break over a live hijack clears the hijack's cause with it.
func enter_break_state(state: String, duration_ms: int, cause := "") -> void:
	will_break_cause = cause
	will_break_state = state
	will_break_until_ms = Arena.now_tick_of(self) + duration_ms
	will = will_max
	_on_break_entered()


## Extension point for a subtype whose own state machine must not survive into
## a break — plain on `Actor`, which has no such machine. `EnemySquare`
## overrides it to reset a stale combat FSM state that would otherwise keep
## computing progress against a target the break just walked away from.
func _on_break_entered() -> void:
	pass


## Back to a plain body with nothing carried over: the affordance belongs to the
## yield, and every break state's target was the break's rather than the body's
## own. The authority calls it once the deadline passes
## (`VerbController._tick_break_expiry`); a subtype with its own state machine to
## reset extends it.
func _leave_break_state() -> void:
	will_break_state = ""
	will_break_until_ms = 0
	will_break_cause = ""
	dialogue_affordance_open = false
	attention_id = ""


## The peer this body is attending to, or null. `attention_id` is what
## replicates; this is where the string turns back into a body — for an
## observer's attention line, and for a broken body walking toward or away from
## whatever its break pointed it at.
func _attention_target() -> Actor:
	if attention_id.is_empty():
		return null
	for peer in peers():
		var candidate: Actor = peer
		if candidate.actor_id == attention_id:
			return candidate
	return null


func _stop_moving() -> void:
	movement_component.input_direction = Vector2.ZERO
	movement_component.speed_scale = 1.0


func _flee_from(pursuer: Actor) -> void:
	if pursuer == null:
		_stop_moving()
		return
	var away := global_position - pursuer.global_position
	if away.is_zero_approx():
		_stop_moving()
		return
	movement_component.input_direction = away.normalized()
	movement_component.speed_scale = 1.0


## Closing the gap on `target`. `speed_scale` is the caller's: a hostile closes
## at a fraction of a walk so the approach itself is readable, and a broken
## player walks at its own pace.
func _approach(target: Actor, speed_scale: float = 1.0) -> void:
	var toward := target.global_position - global_position
	if toward.is_zero_approx():
		_stop_moving()
		return
	movement_component.input_direction = toward.normalized()
	movement_component.speed_scale = speed_scale


func _turns_elapsed() -> int:
	return turns_taken


## Whether a verb may reach this body at all. Plain `true` here — an ordinary
## body is always a legal target — and overridden by `PlayerActor`, whose corpse
## has to leave the target set for the length of the death delay (#83). Read by
## `peers()` below, which is the one lens every target search, attention line and
## observer roll already looks through.
func is_targetable() -> bool:
	return hp > 0.0


## An opposite-disposition, targetable, standing body relative to the asking
## actor: a hostile is this actor's opponent only if it is standing/targetable
## and the two are on opposite sides of the player/hostile line (D-MANA symmetry
## — combat is a relationship between a player and a hostile, not a disposition
## read in isolation).
##
## Deliberately a sibling of `TurnBasedCombat._is_standing_hostile` rather than a
## replacement for it: that one answers the absolute question ("is this body
## still a live hostile"), which is still the right one where no second actor is
## in the frame.
func is_opponent_of(other: Actor) -> bool:
	if other == null or other.hp <= 0.0 or not other.is_targetable():
		return false
	if self is PlayerActor:
		return other.disposition_kind() == DISPOSITION_HOSTILE
	if other is PlayerActor:
		return disposition_kind() == DISPOSITION_HOSTILE
	return false


func has_rumor() -> bool:
	return not rumors.is_empty()


## One rumor, spent. An empty dictionary when there is nothing left to give up,
## so a caller can fall back without having to ask twice.
func take_rumor() -> Dictionary:
	if rumors.is_empty():
		return {}
	var rumor: Dictionary = rumors[0]
	rumors.remove_at(0)
	return rumor


## How far another actor's perception reaches to spot this one — sneak and
## crouch each halve it, and the two stack.
func perception_multiplier() -> float:
	if movement_component == null:
		return 1.0
	var mult := movement_component.perception_multiplier()
	if height_layer == HeightLayer.CROUCHED:
		mult *= movement_component.movement_params.crouch_perception_multiplier
	return mult


## `killer_id` is who landed the blow, carried through rather than looked up:
## only the resolving verb knows it, and the oracle needs it to write a
## replacement persona that names the death (C4).
##
## A player emptied of HP is downed (D-DOWNED). Every other body dies at the
## blow, with no downed window (D-BRAVEST: hostiles have no downed state).
##
## `blow_verb` and `blow_type` describe the blow for the death frame (RFC 0013
## B2, D-OVERKILL): the verb that landed it ("" when none, which reports
## `strike`) and its engine damage type ("" when untyped). Measured at the same
## edge as the killer, against the HP the body had before this blow.
func take_damage(
	amount: float, killer_id: String = "", blow_verb: String = "", blow_type: String = ""
) -> void:
	verb_momentum_component.note_damage(amount)
	var hp_before := hp
	var was_alive := hp_before > 0.0
	hp = maxf(0.0, hp - amount)
	if hp < hp_before:
		hp_lost.emit(hp_before - hp, hp <= 0.0)
	if was_alive and hp <= 0.0:
		last_killer_id = killer_id
		_measure_killing_blow(amount, hp_before, blow_verb, blow_type)
		if self is PlayerActor:
			_on_downed(killer_id)
		else:
			_release_corpse_collision()
			_on_death()


## A killed non-player stops being an obstacle on the killing blow (#459). Its
## node lives on for the fade, which runs on the render clock; were the body
## solid until the free, how long it blocked a walk would depend on the frame
## rate (D-WALL), not on the turn it died (D-TURN). Only the layer is dropped,
## the way `GuardedBody` drops its mask for a dodge. A player is never released:
## its downed body stays where it fell (D-DOWNED). Idempotent.
func _release_corpse_collision() -> void:
	if self is PlayerActor:
		return
	collision_layer = 0


## Stamps `killing_blow`, on the authority only (D-AUTH). Read through the arena
## rather than this body, because a player body's own authority can name its
## owning peer. A body in no arena is a bare fixture and measures; offline the
## arena is the authority.
func _measure_killing_blow(
	amount: float, hp_before: float, blow_verb: String, blow_type: String
) -> void:
	var arena := Arena.containing(self)
	if arena != null and not arena.is_multiplayer_authority():
		return
	killing_blow = KillingBlow.measure(amount, hp_before, blow_verb, blow_type, hp_max)


## The one edge, not the state: a body already at zero being hit again is not a
## second downing, which is why `take_damage` reads `was_alive` rather than
## `hp <= 0` alone. Players only. The death itself comes later, out of the
## downed state (D-DEATH), through `_on_death` below.
func _on_downed(killer_id: String) -> void:
	var arena := Arena.containing(self)
	if arena != null:
		arena.game_over.handle_downed(self as PlayerActor, killer_id)


## Routed to the arena rather than left as a no-op extension point, because both
## halves of what a death means are the arena's: a player's death opens the
## D-DEATH flow, and anything else's has to be remembered so it does not stand
## back up when the floor is rebuilt.
func _on_death() -> void:
	var arena := Arena.containing(self)
	if arena != null:
		arena.game_over.handle_death(self)


## Gives back the ceiling the downed panel spent and zeroes the tracker, so a
## meditation or respawn undoes that spend alone, never the scar's cut
## or the vitals bonus. Idempotent: a second call restores nothing.
func _restore_downed_ceiling() -> void:
	hp_max += _downed_ceiling_spent
	_downed_ceiling_spent = 0.0


## An attached ENet peer can remain present for one frame after it closes.
## Only a connected transport is safe for RPC calls.
func _has_active_multiplayer_peer() -> bool:
	if not multiplayer.has_multiplayer_peer():
		return false
	var peer := multiplayer.multiplayer_peer
	return peer != null and peer.get_connection_status() == MultiplayerPeer.CONNECTION_CONNECTED


## Sibling bodies. B1's arena is one flat container, so an actor's neighbours
## are exactly the other Actors under the same parent.
func peers() -> Array:
	var found: Array = []
	var parent := get_parent()
	if parent == null:
		return found
	for sibling in parent.get_children():
		if sibling is Actor and sibling != self and (sibling as Actor).is_targetable():
			found.append(sibling)
	return found


## The closest peer within `reach`, or null. `exclude` is called with a
## candidate peer and, if it returns true, that peer is skipped — the player's
## aim and the enemy's target search share this loop and differ only in who
## they refuse to target. Measured edge to edge, like every other reach.
func nearest_peer_in_range(reach: float, exclude: Callable = Callable()) -> Actor:
	var nearest: Actor = null
	var best := reach
	for peer in peers():
		var other: Actor = peer
		if exclude.is_valid() and exclude.call(other):
			continue
		var distance := edge_distance_to(other)
		if distance <= best:
			best = distance
			nearest = other
	return nearest


## Alpha survives the height dimming — a crouched square is darker, not fading
## out. The exhaustion tell (RFC 0006 B5) tints on top of `body_color()` rather
## than inside it — the player's override is an identity that ignores
## disposition but must still show exhaustion — and before the dimming, so a
## crouched exhausted square reads as both. Its tremor adds onto the height
## offset the same way. `_tell_overridden_by_body_color()` gives a momentary
## base colour (the enemy windup flash) the same "reading, not a blend" outcome
## the hit-flash override below already has, or a woozy hostile's own alarm
## colour would read as diluted instead of urgent. The rider mark (RFC 0014 B4,
## `RiderMark`) composes on top of the tell, is skipped under the windup flash
## the same way, and loses to the hit flash by its later overwrite.
func _update_body_visual() -> void:
	var base_color := body_color()
	var tint := (
		base_color
		if _tell_overridden_by_body_color()
		else exhaustion_component.tell_color(base_color)
	)
	if not _tell_overridden_by_body_color():
		tint = RiderMark.tint(self, tint)
	var fill := HeightLayer.fill_multiplier(height_layer)
	_body.color = Color(tint.r * fill, tint.g * fill, tint.b * fill, tint.a)
	# Applied after the height dimming rather than through it: the flash is an
	# overlay saying "this landed", not a reading of state, so a crouched square
	# still flashes at full strength. Overriding here rather than in
	# `body_color()` is what lets the player flash at all — its own override
	# returns an identity colour that ignores everything else about the body.
	if hit_feedback_component.is_body_flashing():
		_body.color = hit_feedback_component.body_flash_color()
	_body.position = (
		_body_rest_position
		+ Vector2(0.0, HeightLayer.offset(height_layer))
		# wall-clock: presentation
		+ exhaustion_component.tremor_offset(Time.get_ticks_msec())
	)
	# Independent of the colour and position writes above, so the order among the
	# three does not matter. Scaled about `Body.pivot_offset`, which both scenes
	# set to the rect's own centre — without that the body would grow toward its
	# bottom-right corner instead of about its middle.
	_body.scale = HeightLayer.scale(height_layer)


func _update_bars() -> void:
	_mana_bar.value = mana_component.percent() / 100.0
	_track_hp_change()
	_hp_bar_ghost.value = _hp_ghost_display_percent() / 100.0
	_hp_bar.value = _hp_fill_display_percent() / 100.0
	_will_bar.value = will_percent() / 100.0
	_will_bar_fill.bg_color = _will_bar_fill_color()
	_mana_bar_track.bg_color = _mana_bar_track_color()


## Nothing announces a hit to the side that draws it — `take_damage()` writes
## `hp` and the authority replicates the number — so the animation is armed by
## noticing the value moved, the same way `AttentionLine` watches a replicated
## deadline rather than being told a fresh observe landed. Gaining HP snaps:
## only losing it is a reading worth drawing out.
func _track_hp_change() -> void:
	var current := hp_percent()
	if is_equal_approx(current, _hp_last_seen_percent):
		return
	if current < _hp_last_seen_percent:
		# Read both displays before the animation is re-aimed, so a second hit
		# mid-animation continues from where each half is rather than snapping
		# back to where the first hit started.
		_hp_fill_from_percent = _hp_fill_display_percent()
		_hp_ghost_from_percent = _hp_ghost_display_percent()
	else:
		_hp_fill_from_percent = current
		_hp_ghost_from_percent = current
	_hp_anim_to_percent = current
	_hp_anim_started_ms = Time.get_ticks_msec()  # wall-clock: presentation
	_hp_last_seen_percent = current


func _hp_fill_display_percent() -> float:
	return _hp_anim_percent(_hp_fill_from_percent, feedback_params.hp_fill_shrink_ms)


func _hp_ghost_display_percent() -> float:
	return _hp_anim_percent(_hp_ghost_from_percent, feedback_params.hp_ghost_catchup_ms)


## Clamped at both ends, so a finished animation simply reports the real number
## rather than drifting past it — and a span tuned to zero disables the
## animation instead of dividing by it.
func _hp_anim_percent(from_percent: float, span_ms: int) -> float:
	if span_ms <= 0:
		return _hp_anim_to_percent
	var elapsed := float(Time.get_ticks_msec() - _hp_anim_started_ms)  # wall-clock: presentation
	return lerpf(from_percent, _hp_anim_to_percent, clampf(elapsed / float(span_ms), 0.0, 1.0))


## Only the will bar's *fill* is tinted. Modulating the whole bar would drag the
## fixed track along with it, and the track is what makes the fill legible.
##
## HP is drawn as a pair: `HpBarGhost` sits behind `HpBar` in the same rect and
## owns the track, and `HpBar` contributes only a fill. A track of its own would
## paint over the ghost segment, which is the entire thing the pair exists to
## show.
func _style_bars() -> void:
	_hp_bar_ghost.add_theme_stylebox_override(
		"fill", _flat_box(feedback_params.hp_ghost_fill_color)
	)
	_hp_bar_ghost.add_theme_stylebox_override("background", _outlined_box(HP_BAR_TRACK_COLOR))
	_hp_bar.add_theme_stylebox_override("fill", _flat_box(HP_BAR_FILL_COLOR))
	_hp_bar.add_theme_stylebox_override("background", _flat_box(Color.TRANSPARENT))
	_will_bar_fill = _flat_box(WILL_BAR_FILL_COLOR)
	_will_bar.add_theme_stylebox_override("fill", _will_bar_fill)
	_will_bar.add_theme_stylebox_override("background", _outlined_box(WILL_BAR_TRACK_COLOR))
	# Mana draws its pool tokens, with the same outline as its neighbours. The
	# track goes through an override this class owns, so the per-frame recompute
	# has somewhere to write the refusal flash; its base is the token, never read
	# back off the override, which holds whatever the flash last left there.
	_mana_bar_track = _outlined_box(UITokens.POOL_MANA_TRACK)
	_mana_bar.add_theme_stylebox_override("background", _mana_bar_track)
	_mana_bar.add_theme_stylebox_override("fill", _flat_box(UITokens.POOL_MANA))


## The same disposition reading the body already carries, on the will bar: a
## square you are halfway to talking round should look it while you are still
## working on its will. Doubled before the clamp, because at 1:1 a square you
## had genuinely swung round still drew as very nearly the neutral blue.
func _will_bar_fill_color() -> Color:
	# The flash outranks the disposition tint for as long as it runs: what a
	# social verb just did to this bar is more urgent than how the square feels.
	if hit_feedback_component.is_will_bar_flashing():
		return hit_feedback_component.will_bar_flash_color()
	var weight := absf(disposition) * feedback_params.will_saturation_multiplier
	var toward := WILL_BAR_FRIENDLY_COLOR if disposition >= 0.0 else WILL_BAR_HOSTILE_COLOR
	return WILL_BAR_FILL_COLOR.lerp(toward, minf(weight, 1.0))


## The same flash-outranks-base precedence `_will_bar_fill_color()` uses, on the bar that refuses
## a verb rather than the bar a verb empties. The fill is the pool hue already, so the flash
## lights the track, and only when mana was the pool that was short: a body-short refusal is the
## body bar's to show.
func _mana_bar_track_color() -> Color:
	if hit_feedback_component.is_pool_flashing(ManaComponent.POOL):
		return hit_feedback_component.mana_bar_flash_color()
	return UITokens.POOL_MANA_TRACK


func _flat_box(color: Color) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	return box


func _outlined_box(color: Color) -> StyleBoxFlat:
	return _outlined(_flat_box(color))


func _outlined(box: StyleBoxFlat) -> StyleBoxFlat:
	box.set_border_width_all(int(feedback_params.bar_outline_width_px))
	box.border_color = feedback_params.bar_outline_color
	return box
