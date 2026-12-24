class_name VerbController
extends Node

## D-AUTH: every verb resolves here, on the multiplayer authority, and every
## resolution emits a contract Event — including a refused one. A verb that
## fails silently is a hole in the record the oracle mines for motifs.

const HISTORY_LEN := 3
const TARGETED_VERBS := [
	VerbParams.STRIKE,
	VerbParams.OBSERVE,
	VerbParams.PERSUADE,
	VerbParams.INTIMIDATE,
	VerbParams.DECEIVE,
	VerbParams.SOOTHE,
]
## Verbs whose cost column is a rate, not a charge: block at 6/s and sprint at
## 4/s. `_physics_process` takes their cost per second for as long as the stance
## is held, so `_apply` must not also charge them flat on the press.
##
## Block used to carry a second exemption as well — it was never gated on the
## pool at all, on the grounds that it is the exhausted player's last answer.
## B4 retires that: D-RED gives *every* verb a roll rather than a refusal once
## the pool is empty, so block keeps its last-answer standing through the roll
## every other verb gets instead of through a list of its own.
const DRAINED_WHILE_HELD := [VerbParams.BLOCK, VerbParams.SPRINT]
const DEFAULT_PERCEPTION_RANGE := 320.0
## The gate reason a red roll answers for. The other three (`staggered`,
## `cooldown`, `range`) stay hard refusals — no roll buys you out of them.
const MANA_GATE_REASON := "mana"
const RANGE_GATE_REASON := "range"

## The four verbs that spend will rather than hp. Soothe is in the list because
## it is aimed and costed like the rest, not because it damages anything.
const SOCIAL_VERBS := Infusion.SOCIAL_VERBS

static var _fallback_epoch := LinkBuffer.new().epoch()

@export var verb_params: VerbParams = preload("res://resources/defaults/verb_params.tres")
@export var social_params: SocialParams = preload("res://resources/defaults/social_params.tres")

## The run-clock tick of this body's last resolution, or -1 before its first —
## what `ms_since_last_verb` is measured against (D-WALL). The contract field
## keeps its name; its value is clock ticks, one per nominal millisecond.
var last_verb_at_tick := -1

## The oracle's per-verb offsets for this body (D-VERBMOD): `{verb: {column:
## delta}}`, absolute and additive, already clamped on the oracle. Written by
## `apply_verb_modifiers` and by nothing else, on the authority (D-AUTH), and
## replicated to every peer by the server-owned synchronizer in
## `player_actor.tscn` — the owning peer reads its own reach off this (its aim
## and where a fight begins), so a layer only the authority held would put that
## reading a round trip behind the body it describes.
##
## Nothing clears it on death, rebirth or reset (A1). The oracle owns verb
## proficiency, and the next complete `verbs` object on a refresh replaces the
## whole set — the same treatment vitals get.
var verb_modifiers: Dictionary = {}

var _history: Array = [null, null, null]
var _sequence := 0
## The `damage_type` of this body's previous verb Event, "" when untyped: what a
## `when` on `last_damage_type` reads (RFC 0012 B10, an RFC 0012 proposal).
var _last_damage_type := ""

@onready var _actor := get_parent() as Actor


func _ready() -> void:
	verb_params = verb_params.duplicate(true)
	social_params = social_params.duplicate(true)


## One refresh frame's `verbs` object, stored whole. The frame is an absolute,
## complete set derived from current proficiency, so it *replaces* the stored
## layer rather than accumulating onto it: an empty object clears the layer, and
## a reconnect's resend cannot double-count.
##
## Filtered to the fixed thirteen and to `VerbSpec`'s four columns even though
## `ContractLinkChecks` already refuses anything else on the wire — this is
## reachable by a direct call too, and garbage stored here would replicate to
## every peer. Reassigned rather than edited in place, the convention
## `SkillLedger` already follows: a `MultiplayerSynchronizer` watches the
## property, not the Dictionary behind it.
func apply_verb_modifiers(verbs: Dictionary) -> void:
	var known := verb_params.verbs()
	var filtered := {}
	for key: Variant in verbs:
		var verb := str(key)
		if not verb in known or typeof(verbs[key]) != TYPE_DICTIONARY:
			continue
		var offsets: Dictionary = verbs[key]
		var columns := {}
		for field: String in EffectInterpreter.FIELDS:
			if offsets.has(field):
				columns[field] = float(offsets[field])
		if not columns.is_empty():
			filtered[verb] = columns
	verb_modifiers = filtered


## The verb's spec as this body actually has it: the authored columns with the
## proficiency layer on top. Null outside the fixed thirteen, the same answer
## `VerbParams.get_spec` gives and for the same reason. A debug build asserts on
## an id outside `VerbParams.VERB_IDS`: every caller is our own code passing a
## `VerbParams` constant, so an unknown id is a typo, not input. Release strips
## the assert and keeps the null. The check is a scan of the const list rather
## than `verb_params.verbs()`, which would allocate on a path this hot.
##
## With no offset for the verb it hands back the live sub-resource rather than a
## copy. `TurnBasedCombat.reach_px` asks this six times per `_physics_process`
## tick through `_in_combat`, and a duplicate per verb per tick is not worth
## paying for a layer that is empty in every offline run. The result is read-only
## to callers; every mutator (`RunState`, `DebugLoadout`, the arena's spawn)
## keeps writing through `verb_params` directly.
func modified_spec(verb: String) -> VerbSpec:
	assert(verb in VerbParams.VERB_IDS, "modified_spec: unknown verb '%s' (D-VERBS)" % verb)
	var spec := verb_params.get_spec(verb)
	if spec == null or not verb_modifiers.has(verb):
		return spec
	return EffectInterpreter.apply_verb_modifier(spec, verb, verb_modifiers)


## Where a held stance's cost is actually taken: block and sprint drain per
## second for as long as they are held, instead of the flat charge `_apply()`
## takes for every other verb (see the DRAINED_WHILE_HELD skip there). This runs
## here rather than in `ManaComponent`'s own `_physics_process` — the component's
## `current` replicates from the server (D-AUTH), and this is the only node whose
## authority actually matches that: the actor body's own authority belongs to the
## owning peer, but VerbController's is pinned to the server regardless of who
## owns the body. Out-of-combat recovery belongs to `TurnBasedCombat`, not this
## held-stance drain.
##
## The whole block is gated on `_in_combat()` (D-MANA: mana is spent only in
## combat), and the drain never rolls — the one roll a held stance gets happened
## when it was requested. What it does have is a floor: one full pool in the red
## force-releases the stance, which is the only thing stopping a held block from
## running the actor arbitrarily deep.
##
## Break expiry runs ahead of that gate: a body that broke and fled out of range
## is out of combat by construction, and its break still has to end. A player's
## break also ends there once its fight does (#871).
func _physics_process(delta: float) -> void:
	if not is_multiplayer_authority():
		return
	_tick_break_expiry()
	if not _in_combat():
		return
	if _actor.blocking:
		_actor.body_component.spend(modified_spec(VerbParams.BLOCK).cost * delta)
		if _at_drain_floor():
			# Set inline rather than through `release_block()`, the same way
			# sprint's own reversion below is written: this is the drain's own
			# floor, not a peer lifting the button.
			_actor.blocking = false
			_actor.block_press_is_fresh = false
	if _actor.movement_component == null:
		return
	if _actor.movement_component.mode == MovementComponent.Mode.SPRINT:
		_actor.body_component.spend(modified_spec(VerbParams.SPRINT).cost * delta)
		# Rolling for the press is not enough on its own: a sprint that started
		# on a full pool would otherwise keep running for free once the pool
		# emptied under it. Same reversion `release_stance("sprint")` performs.
		if _at_drain_floor():
			_actor.movement_component.mode = MovementComponent.Mode.WALK


## The one place every body's break ends on the authority, whatever kind of body
## it is and whether or not it is still in a fight. Here because this node's
## authority is the server's for every body, and `is_will_broken()` is exact
## only on the process that advances the clock; the cleared state then
## replicates to whichever peer is driving the body.
##
## A player's break also ends once no hostile is in reach (#871, D-SOCIAL, option
## (c)): out of combat the run clock does not advance for a body that cannot act
## (D-TURN), so the deadline alone would never arrive and the break would hold
## the body for good. In a fight nothing changes — `_pass_broken_turn` still
## passes the broken turn, so beats move the clock toward the deadline.
func _tick_break_expiry() -> void:
	if _actor.will_break_state.is_empty():
		return
	if not _actor.is_will_broken() or _player_break_outlived_its_fight():
		_actor._leave_break_state()


## True for a `PlayerActor` whose turn controller is running and has no hostile
## in reach of it. Asks `TurnBasedCombat.is_combat_for` directly, the predicate
## that gates combat, mana and `_pass_broken_turn`, rather than `_in_combat()`:
## that one falls back to a real-time check when the controller is disabled,
## which would end every break in a bare arena. Enemies and NPCs are unchanged
## (their wall-clock break is #618, a separate question on the same axis).
func _player_break_outlived_its_fight() -> bool:
	if not _actor is PlayerActor:
		return false
	var arena := Arena.containing(_actor)
	if arena == null or arena.turn_controller == null or not arena.turn_controller.enabled:
		return false
	return not arena.turn_controller.is_combat_for(_actor)


## One full pool below zero — the same cap D-RED prices a deficit against, so a
## stance can run into the red exactly as far as a flat-cost verb can spend into
## it, and no further.
func _at_drain_floor() -> bool:
	return _actor.body_component.is_at_floor()


## The only entry point a peer can reach. `call_local` so the listen server's own player
## takes the same path as a remote one. A sender who is not the body's owner is refused.
@rpc("any_peer", "call_local", "reliable")
func request_verb(verb: String, aim: Dictionary, dodge_prediction_id: int = 0) -> void:
	if not is_multiplayer_authority() or SenderGuard.refuses_body(self, _actor, "request_verb"):
		return
	var sender_id := multiplayer.get_remote_sender_id()
	var arena := Arena.containing(_actor)
	if _actor is PlayerActor and arena != null:
		# A held step is settled before a turn-spending verb resolves (#497, R6),
		# keyed on the verb a backlash will actually resolve, not the one pressed.
		BacklashRemap.expire_if_due(_actor)
		var spends_turn := TurnBasedCombat.TURN_ACTIONS.has(BacklashRemap.remap_verb(_actor, verb))
		if (
			spends_turn
			and not arena.turn_controller._admit_non_move_decision(_actor as PlayerActor)
		):
			_acknowledge_dodge(verb, dodge_prediction_id, false, sender_id)
			return
		arena.turn_controller._begin_or_join_battle(_actor as PlayerActor, true)
		if not arena.turn_controller.can_player_act(_actor as PlayerActor):
			_acknowledge_dodge(verb, dodge_prediction_id, false, sender_id)
			return
	var event := resolve(verb, aim)
	_acknowledge_dodge(
		verb,
		dodge_prediction_id,
		not event.is_empty() and event.get("outcome") == "success",
		sender_id
	)


func _acknowledge_dodge(verb: String, prediction_id: int, accepted: bool, sender_id: int) -> void:
	if verb != "dodge":
		return
	if sender_id <= 0 or sender_id == multiplayer.get_unique_id():
		if _actor is PlayerActor:
			(_actor as PlayerActor).acknowledge_dodge_prediction(prediction_id, accepted)
		return
	_dodge_request_result.rpc_id(sender_id, prediction_id, accepted)


@rpc("authority", "call_remote", "reliable")
func _dodge_request_result(prediction_id: int, accepted: bool) -> void:
	if _actor is PlayerActor:
		(_actor as PlayerActor).acknowledge_dodge_prediction(prediction_id, accepted)


## What a backlash does to a press, applied at the two entry points a press can
## arrive through and nowhere else (D-BACKLASH). The logic itself lives in
## `BacklashRemap`: this controller learns *that* a verb can come out as another
## one, never *how*. Expiry is checked here too, so the first press past the
## deadline is already clean.
func _through_backlash(verb: String, aim: Dictionary) -> Array:
	BacklashRemap.expire_if_due(_actor)
	return [BacklashRemap.remap_verb(_actor, verb), BacklashRemap.remap_aim(_actor, aim)]


## Block's release edge: not a verb of its own (D-VERBS keeps the set at
## thirteen), just the state a held block reverts to when the button lifts.
@rpc("any_peer", "call_local", "reliable")
func release_block() -> void:
	if not is_multiplayer_authority() or SenderGuard.refuses_body(self, _actor, "release_block"):
		return
	_actor.blocking = false
	_actor.block_press_is_fresh = false


## Sprint/sneak/crouch's release edge — same reasoning as release_block: the
## verb itself entered the stance, this is only its reversion.
@rpc("any_peer", "call_local", "reliable")
func release_stance(verb: String) -> void:
	if not is_multiplayer_authority() or SenderGuard.refuses_body(self, _actor, "release_stance"):
		return
	match verb:
		"sprint", "sneak":
			_actor.movement_component.mode = MovementComponent.Mode.WALK
		"crouch":
			_actor.height_layer = HeightLayer.GROUND


## Returns the emitted Event so a caller can assert on it; the Event has
## already been handed to the sink by the time this returns.
func resolve(verb: String, aim: Dictionary) -> Dictionary:
	if _actor is PlayerActor:
		var arena := Arena.containing(_actor)
		if arena != null:
			arena.turn_controller._begin_or_join_battle(_actor as PlayerActor, true)
			if not arena.turn_controller.can_player_act(_actor as PlayerActor):
				return {}
	var through := _through_backlash(verb, aim)
	return _resolve(through[0], through[1])


func _resolve(verb: String, aim: Dictionary) -> Dictionary:
	# D-WINDOW: any next action ends a dodge or block response, including
	# non-decision verbs and refused decisions. The turn count below remains
	# limited to actual turn actions.
	_actor.close_iframes()
	_actor.block_press_is_fresh = false
	# Read before `_apply()`: a decision is judged by the state it was taken in,
	# so the blow that downs the last opponent in reach still spends the turn.
	var arena := Arena.containing(_actor)
	var was_in_combat := arena != null and arena.turn_controller.is_combat_for(_actor)
	var spec := verb_params.get_spec(verb)
	if spec == null:
		push_error("verb: %s is outside the fixed thirteen" % verb)
		return {}
	var is_decision := TurnBasedCombat.TURN_ACTIONS.has(verb)
	var target := _target_for(verb, aim)
	var ctx := build_ctx(target)
	# Folded before the gate rather than after it, so a skill that shortens a
	# cooldown or extends a reach is what the gate and the apply both read — an
	# effective spec that only reached `_apply` would let the gate refuse a verb
	# the skill had already made legal.
	# The world a `when` reads (RFC 0012 B10): the terrain under the body now and
	# the type of its previous Event, read before this Event updates it.
	var world := WorldReader.read(_actor, _last_damage_type)
	# RFC 0016 B3 (D-HOLD): a held press selects no armed skill. The aim is the
	# client's request; the authority reads only a literal `true` (`Hold.requested`).
	var interpreted := EffectInterpreter.effective_spec(
		_actor, verb, spec, ctx, world, Hold.requested(aim)
	)
	var effective: VerbSpec = interpreted["spec"]
	var skill_mana_cost: float = interpreted["skill_mana_cost"]
	var fired_skill_ids: Array = interpreted["fired_skill_ids"]
	# D-TYPE: the type comes from the authority's ledger, never from the aim, and
	# a disabled type is neutralised here, before anything reads a resistance. A
	# hostile's spawn `blow_type` is the fallback when no skill typed the strike
	# (RFC 0014 B5): the authority's too, never the aim's, and `dark` and `light`
	# are neutralised by the same call. Strike only: `stamp` runs on every verb.
	var strike_type := Attack.engine_type(interpreted["strike_damage_type"])
	if strike_type.is_empty() and verb == VerbParams.STRIKE and _actor is EnemySquare:
		strike_type = Attack.engine_type((_actor as EnemySquare).blow_type)
	# A drifting aim cannot line the shot up, so it costs reach — folded onto the
	# same per-resolution duplicate woozy folds `cooldown_turns` onto, and gone
	# with it the moment this resolution ends.
	BacklashRemap.apply_drift(effective, aim)
	strike_type = VerbPayment.begin(_actor, verb, spec, effective, aim, strike_type)
	# The break deadline before the verb, so a break can be recognised as a
	# *change* to it. `build_ctx` snapshots before the cost is paid, which is why
	# the breaking event's own `target_will_pct` is still nonzero — and soothe
	# reaches `follow` without spending any will at all. Diffing the deadline is
	# the one reading that catches every verb, including that one.
	var break_deadline_before := 0 if target == null else target.will_break_until_ms
	var outcome := _gate(verb, effective, target)
	# D-RED: an unaffordable verb in combat is not refused, it is *rolled for*.
	# The gate still says "fail" — it is a pure predicate and stays one — so the
	# roll happens here, on the one refusal a roll can answer for. The reason is
	# kept: a shape is attempted on a pass or a roll, never on a hard refusal.
	var refusal := "" if outcome == "success" else _gate_fail_reason(verb, effective, target)
	# D-BIGBLOW: a prepared strike whose target stepped away was still swung.
	if refusal == RANGE_GATE_REASON and verb == VerbParams.STRIKE and _actor is EnemySquare:
		(_actor as EnemySquare).big_blow.swing()
	if refusal == MANA_GATE_REASON:
		if _roll_the_red(verb, effective, ctx):
			outcome = "success"
	if outcome == "success":
		outcome = _apply(verb, effective, target, aim, skill_mana_cost, strike_type)
		# RFC 0012 B6: the fired skills' timed `attr.*` / `resource.*` modifiers, on
		# the skill mana cost's "only if `_apply` is reached" gate, so a refused press
		# buys nothing. Before the shapes below, so the firing cast reads its own.
		StatModifiers.apply(_actor, interpreted[EffectInterpreter.TIMED_MODIFIERS_KEY])
		# #782: the fired skills' effects applied, so this is where every peer's
		# fire line is stamped, on the same "`_apply` reached" gate. The Event's
		# `skills_fired` below stays pre-gate: the oracle credits a match.
		EffectInterpreter.stamp_applied(_actor, fired_skill_ids)
		AuraForm.pulse(_actor, fired_skill_ids, verb, ctx, world)
	elif verb in SOCIAL_VERBS:
		_stamp_mana_gate_fail(verb, effective, target)
	if target != null and target.will_break_until_ms > break_deadline_before:
		ctx["social_break"] = target.will_break_state
	VerbPayment.stamp(ctx, effective)
	Clash.stamp(ctx, effective)
	var event := _event(verb, outcome, target, ctx, fired_skill_ids)
	_actor.verb_momentum_component.settle(verb, event)
	StrikeSwing.stamp(
		event, strike_type, target, verb == VerbParams.STRIKE and outcome == "success"
	)
	_last_damage_type = str(event.get(ContractVocabulary.DAMAGE_TYPE_FIELD, ""))
	EventSink.submit(event)
	# RFC 0012 B9 (an RFC 0012 proposal): the shapes this verb carried, after its
	# Event and on its tick.
	var attempted := refusal.is_empty() or refusal == MANA_GATE_REASON
	ShapeCast.after_resolution(_actor, interpreted["shapes"], event, attempted)
	_record(verb)
	# D-TURN: a refused decision is still the decision spent. Counted before the
	# turn controller runs the beat, so a hostile answering this decision reads a
	# body that has already taken it.
	if is_decision:
		_actor.turn_count += 1
	if _actor is PlayerActor and arena != null:
		var turns_before := _actor.turns_taken
		arena.turn_controller.player_action_resolved(_actor as PlayerActor, verb)
		if TurnBasedCombat.TURN_ACTIONS.has(verb):
			if was_in_combat:
				# `TurnBasedCombat` advanced the clock for this decision already.
				arena.on_turn_consumed()
			elif _actor.turns_taken == turns_before:
				# A beat that already spent this body's turn must not spend it twice.
				arena.on_turn_consumed(_actor)
	# D-LADDER: asked after the beat, so a tell already prepared has spent its turn on the clock.
	if (
		verb in SOCIAL_VERBS
		and target is EnemySquare
		and target.disposition_kind() != Actor.DISPOSITION_HOSTILE
	):
		target.move_stumble_to_run_clock(TimelineClock.interval(target))
	return event


## A refused social verb is the one refusal a player cannot see: no body moves,
## no bar drops, and the press reads as a dropped input rather than as an empty
## pool. So the bar that refused it says so, in the hue of the pool that was short
## (RFC 0018 H4). The route here is never NORMAL or FALLBACK, because `_lacks_mana`
## is `not _can_start`, so `ShortPool.of` always names "body" or "mana".
##
## Scoped to the four social verbs on purpose (R7) — a refused dodge or strike
## already reads as a body that did not move, and flashing for those too would
## bury the one case that needs the explanation.
##
## Only `"mana"` arms it. A staggered or out-of-range refusal has its own
## reading already on screen, and a cooldown is a rhythm the player is meant to
## learn rather than be told about.
##
## Since B4 this means a *failed red roll*, not an outright refusal: in combat
## the pool being empty buys a roll, and only a roll that missed leaves the verb
## with nothing to show for the press.
##
## Stamps a breadcrumb rather than arming the flash directly, the same shape
## `StrikeSwing._stamp_strike`/`_stamp_social` use and for the same reason:
## `resolve()` runs on the authority and nowhere else, so a flash armed by a call
## from here is a flash only the authority's own process ever draws.
## `HitFeedbackComponent` diffs these two fields and arms the bar locally on
## every peer.
func _stamp_mana_gate_fail(verb: String, spec: VerbSpec, target: Actor) -> void:
	if _gate_fail_reason(verb, spec, target) != MANA_GATE_REASON:
		return
	_actor.last_mana_gate_fail_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
	_actor.last_mana_gate_fail_pool = ShortPool.of(_actor, spec).pool_name


## The whole of one attempt past empty mana: the checkpoint onsets that scope to
## it, the roll itself, and whichever consequence the outcome carries. Returns
## whether the verb gets to resolve, and writes the contract's `ctx.red` record
## either way — an Event is the only place the roll is ever visible.
##
## Roll order is load-bearing, not incidental (D-SPLIT): woozy's onset, then
## steeper odds' (which has to move the chance *before* it is rolled against),
## then the success/failure roll, then dark energy on a success or bodily harm
## on a failure. A correct formula rolled in the wrong order desyncs every later
## draw in the same resolution even though no single number is wrong.
func _roll_the_red(verb: String, effective: VerbSpec, ctx: Dictionary) -> bool:
	var pool := ShortPool.of(_actor, effective)
	var exhaustion := _actor.exhaustion_component
	var params := exhaustion.exhaustion_params
	# Captured before this attempt's own credit: a failure that crosses a
	# checkpoint must not also trigger it (A5).
	var before := exhaustion.current
	var deficit := pool.deficit_pct()

	var pre := RedRoll.roll_checkpoints_pre(before, params, _red_rng("pre"))
	var odds := RedRoll.chance(deficit)
	if pre[RedRoll.STEEPER_ODDS]:
		odds = RedRoll.steepened(odds, params)
	if pre[RedRoll.WOOZY]:
		_apply_woozy(effective, params)

	var rolled := RedRoll.attempt(deficit, _red_rng(""), odds)
	var success: bool = rolled["success"]
	var record := RedRoll.record(deficit, rolled, success, pool.pool_name)

	var post_rng := _red_rng("post")
	var post := RedRoll.roll_checkpoints_post(before, params, post_rng, success)
	if success:
		if post[RedRoll.DARK_ENERGY]:
			_surge(effective, params, post_rng, record)
	else:
		exhaustion.credit_failure(params.gain_per_failure)
		if post[RedRoll.BODILY_HARM]:
			# The *accumulated* deficit, read off the pool — not this verb's own
			# cost, which was never spent. Self-inflicted, so the killer is self.
			# Self-harm; a hit taken never adds exhaustion (D-EXHAUST), mirroring
			# `fight._resolve_red_failure`.
			# If it kills, the attempted `verb` is the killing blow's (RFC 0013 B2).
			_actor.take_damage(maxf(0.0, -pool.current), _actor.actor_id, verb)
	ctx["red"] = record
	return success


## Woozy lengthens the actor's own wind-up: this attempt's `cooldown_turns`,
## the one column that means "how long before you can act again" for every verb
## and every body. Rounded up (D-COOLDOWN), so a fraction of a turn is a whole
## turn more rather than nothing.
func _apply_woozy(effective: VerbSpec, params: ExhaustionParams) -> void:
	effective.cooldown_turns = ceili(effective.cooldown_turns * params.woozy_cooldown_multiplier)


## Dark energy's either/or, decided by one seeded sub-roll: the resolution either
## backfires into a canned backlash or hits harder, never both. The power fold
## lands on the same per-resolution duplicate `_apply` is about to read, so it
## reaches `StrikeSwing.resolve`'s damage and `SocialResolution._social_will_damage`'s will damage
## alike and survives nothing past this call.
func _surge(
	effective: VerbSpec, params: ExhaustionParams, rng: RandomNumberGenerator, record: Dictionary
) -> void:
	if rng.randf() < params.dark_energy_backfire_chance:
		var backlash := BacklashCatalog.pick(rng)
		if backlash.is_empty():
			return
		BacklashRemap.apply(_actor, backlash, rng)
		record["backlash_id"] = str(backlash.get("id", ""))
		return
	effective.power *= params.dark_energy_power_multiplier


## The seeded stream one red attempt draws from. `salt` separates the three
## phases of one attempt so a checkpoint's draw cannot shift the success roll.
func _red_rng(salt: String) -> RandomNumberGenerator:
	return resolution_rng("red", salt)


## The seeded stream one draw of this actor's current resolution reads, keyed on
## `tag`, this actor and its sequence number alone — never on
## `Time.get_ticks_msec()`, which the Event id embeds and which is not
## replay-stable. The sequence moves when the resolution's Event is minted, so
## during the resolution it counts this actor's earlier Events. `salt` separates
## two draws that share a tag.
##
## A bare unit fixture has no arena to hold a run seed, so it falls back to a
## generator seeded off the same key: still deterministic, just not tied to a run.
func resolution_rng(tag: String, salt := "") -> RandomNumberGenerator:
	var key := "%s|%s|%d" % [_actor.actor_id, tag, _sequence]
	if not salt.is_empty():
		key = "%s|%s" % [key, salt]
	var arena := Arena.containing(_actor)
	if arena == null or arena.run_state == null:
		var rng := RandomNumberGenerator.new()
		rng.seed = hash(key)
		return rng
	return arena.run_state.rng_for(key)


## D-MANA/D-RED's "in combat" — the predicate mana is spent under and the red is
## rolled under. Turn-based play has an authority on the question already; real
## time asks the same caller-relative question inline, off this actor's own
## widest targeted reach, so a hostile's mana gates exactly as a player's does.
func _in_combat() -> bool:
	var arena := Arena.containing(_actor)
	if arena != null and arena.turn_controller != null and arena.turn_controller.enabled:
		return arena.turn_controller.is_combat_for(_actor)
	if not _actor.is_targetable():
		return false
	var reach := TurnBasedCombat.reach_px(_actor)
	for peer in _actor.peers():
		var other: Actor = peer
		if _actor.is_opponent_of(other) and _actor.edge_distance_to(other) <= reach:
			return true
	return false


## The same question, asked from outside. Meditation's combat gate (D-MEDITATE)
## has to be the predicate mana is already spent under rather than a second
## reading of it, and `_in_combat` is private because nothing outside this
## controller had needed it before.
func is_in_combat() -> bool:
	return _in_combat()


## A parry is not requested, it is what a well-timed block turns into when an
## attack resolves against it — so the defender's Event is minted here rather
## than through `resolve`. A defender who cannot afford the cost does not get
## the conversion at all: the caller should fall through to an ordinary block
## or hit instead of calling this.
func resolve_parry(attacker: Actor) -> Dictionary:
	if not can_afford_parry():
		return {}
	# Nothing is spent. The old net-zero spend/refund round trip existed only to
	# restart the regen delay, and D-MANA retired regeneration — so what is left
	# is the affordability check above, which is what keeps a parry from being
	# the one verb the empty pool still pays for.
	# A parry is the one landed thing that leaves no mark on hp or will, so it
	# gets its own breadcrumb for the feedback component to diff — see
	# `Actor.last_parry_at_ms`.
	_actor.last_parry_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
	return _emit_reaction(VerbParams.PARRY, attacker, build_ctx(attacker))


func can_afford_parry() -> bool:
	return can_afford_reaction(VerbParams.PARRY)


## A reaction drawn for this body (`Clash.react`, D-REACT, an RFC 0020 proposal),
## paid for and reported. Not a decision, so it never enters `_resolve`: no turn,
## momentum, cooldown, skill, backlash or stance moves. The cost is one flat body
## charge, block's included, though a held block drains it as a rate. Returns
## `{}`, with nothing spent, when the body cannot pay.
func resolve_reaction(verb: String, attacker: Actor) -> Dictionary:
	if not can_afford_reaction(verb):
		return {}
	# Before the spend: ctx describes the moment of the attempt.
	var ctx := build_ctx(attacker)
	_actor.body_component.spend(modified_spec(verb).cost)
	return _emit_reaction(verb, attacker, ctx)


## Reads the modified column: a reaction is not a requested verb, so it never
## goes through `effective_spec` and the proficiency layer has to be applied here
## or not at all.
func can_afford_reaction(verb: String) -> bool:
	return _actor.body_component.can_spend(modified_spec(verb).cost)


## The Event of a verb this body answered `attacker` with rather than requested.
## No fired ids: a reaction never runs through `EffectInterpreter` at all.
func _emit_reaction(verb: String, attacker: Actor, ctx: Dictionary) -> Dictionary:
	var event := _event(verb, "success", attacker, ctx, [])
	_last_damage_type = ""
	EventSink.submit(event)
	_record(verb)
	return event


## True when this actor's latest decision was the block it is holding (D-WINDOW):
## a block converts the attacks that land after it, before the body decides again.
func is_parrying() -> bool:
	return _actor.is_blocking() and _actor.block_press_is_fresh


## How many more of this body's own turns must pass before `verb` is ready.
func cooldown_remaining_turns(verb: String) -> int:
	return maxi(0, int(_actor.cooldowns.get(verb, 0)) - _actor.turn_count)


## Forgets the previous Event's type: a respawned body starts with no last Event.
func clear_last_damage_type() -> void:
	_last_damage_type = ""


## Snapshot of the state that made the verb hard or easy, taken before the cost
## is paid — the contract's ctx describes the moment of the attempt.
func build_ctx(target: Actor) -> Dictionary:
	return {
		"hp_pct": _actor.hp_percent(),
		"mana_pct": _actor.mana_component.percent(),
		"body_pct": _actor.body_component.percent(),
		"exhaustion": _actor.exhaustion_component.percent(),
		"target_kind": "none" if target == null else target.disposition_kind(),
		"target_will_pct": null if target == null else target.will_percent(),
		"distance": 0.0 if target == null else _actor.edge_distance_to(target),
		"enemies_in_range": _hostiles_in_range(),
		"ms_since_last_verb": _gap_ticks(),
		ContractLoader.LAST_VERBS_FIELD: _history.duplicate(),
		"telegraph_tier": _incoming_telegraph_tier(),
		"floor": _floor_index(),
	}


## An RPC cannot carry an object reference, so a remote client names its target
## by path and the authority resolves it here rather than trusting a reference
## the client built.
##
## Both aim shapes bypass `Actor.peers()`, so the `is_targetable()` filter that
## keeps a corpse out of every target search does not reach them on its own — a
## cached `attack_target` reference or a stale path would still name the body
## (#83). Refusing it here is what makes "no verb resolves against a dead body"
## true for every caller rather than only for the ones that search first.
func _target_for(verb: String, aim: Dictionary) -> Actor:
	if not verb in TARGETED_VERBS:
		return null
	var target: Actor = null
	if aim.has("target"):
		target = aim["target"] as Actor
	else:
		var path: NodePath = aim.get("target_path", NodePath())
		if path.is_empty():
			return null
		target = _actor.get_node_or_null(path) as Actor
	if target != null and not target.is_targetable():
		return null
	if verb == VerbParams.STRIKE and _actor is PlayerActor and target is PlayerActor:
		if not (
			_actor.will_break_state == SocialParams.BETRAY_STATE
			and _actor.is_will_broken()
			and target.actor_id == _actor.attention_id
		):
			return null
	return target


func _gate(verb: String, spec: VerbSpec, target: Actor) -> String:
	if (
		_is_staggered()
		or _on_cooldown(verb)
		or _lacks_mana(verb, spec)
		or _out_of_range(verb, spec, target)
	):
		return "fail"
	return "success"


## Why the gate refused, for the one caller that needs to *say* so. Deliberately
## a sibling query rather than a wider return from `_gate()`: `Event.outcome` is
## a closed contract enum, and a refusal is a `fail` there no matter what caused
## it. The two read the same four predicates in the same order, which is the
## only reason a reason can be trusted to match the outcome it explains — see
## `test_gate_fail_reason_matches_gate_outcome_for_every_gate_condition`.
## Empty when nothing refused the verb.
func _gate_fail_reason(verb: String, spec: VerbSpec, target: Actor) -> String:
	if _is_staggered():
		return "staggered"
	if _on_cooldown(verb):
		return "cooldown"
	if _lacks_mana(verb, spec):
		return MANA_GATE_REASON
	if _out_of_range(verb, spec, target):
		return RANGE_GATE_REASON
	return ""


func _is_staggered() -> bool:
	return _actor.is_staggered()


func _on_cooldown(verb: String) -> bool:
	return cooldown_remaining_turns(verb) > 0


## Out of combat a verb costs nothing at all (D-MANA), so the pool cannot refuse
## one. In combat an empty pool still reads as "lacking" here — the gate is a
## pure predicate and has to stay one, called twice per resolution — and
## `_resolve` is where that refusal is converted into a roll.
func _lacks_mana(verb: String, spec: VerbSpec) -> bool:
	return _in_combat() and not _can_start(verb, spec)


func _out_of_range(verb: String, spec: VerbSpec, target: Actor) -> bool:
	return verb in TARGETED_VERBS and not _in_range(spec, target)


## A flat-cost verb needs its whole cost sitting in the pool. A drained stance's
## cost is a rate, so comparing the pool against it would be a category error —
## what disqualifies sprint is an empty bar, not a bar shorter than one second
## of running.
func _can_start(verb: String, spec: VerbSpec) -> bool:
	if verb in DRAINED_WHILE_HELD:
		return _actor.body_component.current > 0.0
	return VerbPayment.can_start(_actor, spec)


## Edge to edge, not origin to origin: B1's 48px strike range measured between
## two centres meant a hit needed the two squares pressed together, because a
## depenetrated pair already sits ~47.7px apart. Every reach in the table now
## means reach beyond touching.
func _in_range(spec: VerbSpec, target: Actor) -> bool:
	if target == null:
		return false
	return _actor.edge_distance_to(target) <= spec.range


## One exit so the branch table stays readable. Block and sprint are exempt
## from the flat charge: their cost drains per second while the stance is held
## (see `_physics_process`) rather than being spent on press.
func _apply(
	verb: String,
	spec: VerbSpec,
	target: Actor,
	aim: Dictionary,
	skill_mana_cost: float,
	strike_type: String,
) -> String:
	# D-MANA: mana is spent only in combat. Out of it the verb still resolves and
	# still emits its Event — it is simply free, the same way a held stance's
	# per-second drain stops entirely outside a fight.
	var costed := _in_combat()
	if costed and not verb in DRAINED_WHILE_HELD:
		VerbPayment.charge(_actor, spec)
	# Paid on fire and never refunded, on the same "only if `_apply` is reached
	# at all" gate the verb's own cost already uses: a skill that fired into a
	# swing that then missed still fired. Charged even for a held stance, unlike
	# the verb's own rate-based cost — a skill's cost is a charge, not a rate.
	if costed and skill_mana_cost > 0.0:
		_actor.mana_component.spend(skill_mana_cost)
	# Read before this decision's own turn is counted, so the turn it fires on is
	# the first of its `cooldown_turns` (D-COOLDOWN).
	_actor.cooldowns[verb] = _actor.turn_count + spec.cooldown_turns
	if verb in SOCIAL_VERBS:
		var was_hostile := target != null and target.disposition_kind() == Actor.DISPOSITION_HOSTILE
		var social_outcome := SocialResolution.resolve(_actor, social_params, verb, spec, target)
		_stamp_social(verb, social_outcome, target)
		VerbPayment.attach_social_rider(spec, target, social_outcome)
		if (
			was_hostile
			and target != null
			and target.disposition_kind() != Actor.DISPOSITION_HOSTILE
		):
			var arena := Arena.containing(_actor)
			if arena != null:
				arena.run_state._record_hostile_defeat(target, arena.floor_index, true, _actor)
		return social_outcome
	var outcome := "success"
	match verb:
		"dodge":
			_actor.open_iframes()
			_actor.last_dodge_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
		"strike":
			outcome = StrikeSwing.resolve(
				_actor, spec, target, str(aim.get("shape", "")), strike_type
			)
		"observe":
			outcome = _observe(target)
		"block":
			_actor.blocking = true
			_actor.block_press_is_fresh = true
		"sprint":
			_actor.movement_component.mode = MovementComponent.Mode.SPRINT
		"sneak":
			_actor.movement_component.mode = MovementComponent.Mode.SNEAK
		"jump":
			_actor.height_layer = HeightLayer.AIRBORNE
		"crouch":
			_actor.height_layer = HeightLayer.CROUCHED
	return outcome


## What was said to this body, left on the body it was said to — the same
## receiving-end convention `StrikeSwing._stamp_attacker` follows, because the
## ring is drawn by the target's own component on every peer rather than by the
## caster's.
##
## Reachable only from inside `_apply()`'s social branch, which `resolve()` never
## enters on a gate failure. That is what makes "a refused verb draws nothing"
## (R4) true by construction instead of by a conditional somewhere downstream.
## `target` is non-null here for the same reason it is in `StrikeSwing.resolve()`.
func _stamp_social(verb: String, outcome: String, target: Actor) -> void:
	target.last_social_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
	target.last_social_verb = verb
	target.last_social_outcome = outcome
	target.last_social_from_position = _actor.global_position


## Observe is the cheap verb, and the only state it writes is the window that
## makes the reveal visible — everything else it "reveals" (will, disposition,
## attention) is state the Event and the observer's client can already read.
func _observe(target: Actor) -> String:
	if target == null:
		return "fail"
	target.mark_observed_by(_actor.actor_id, social_params.observed_by_ttl_ms)
	return "success"


## `fired_skill_ids` rides the Event up the link so the oracle can credit those
## skills (D-PREDICT). Always present, empty on every resolution that folded
## nothing — the oracle reads absent and empty the same way, but a field that is
## always there is one less shape for either side to guess at.
func _event(
	verb: String, outcome: String, target: Actor, ctx: Dictionary, fired_skill_ids: Array
) -> Dictionary:
	_sequence += 1
	# The id is the oracle's idempotency key (D-CREDIT). The run epoch survives
	# reconnect retries but changes when a new run starts.
	var arena := Arena.containing(_actor)
	var run_epoch := _fallback_epoch if arena == null else arena.run_state.run_epoch
	var now_tick := Arena.now_tick_of(_actor)
	return {
		ContractVocabulary.EVENT_ID_FIELD:
		"%s|%s|%s|%d|%d" % [run_epoch, _actor.actor_id, verb, now_tick, _sequence],
		ContractVocabulary.EVENT_TICKS_FIELD: now_tick,
		ContractVocabulary.EVENT_ACTOR_TURN_FIELD: _actor.turns_taken,
		ContractVocabulary.EVENT_ACTOR_FIELD: _actor.actor_id,
		ContractVocabulary.EVENT_VERB_FIELD: verb,
		ContractVocabulary.EVENT_OUTCOME_FIELD: outcome,
		ContractVocabulary.EVENT_TARGET_FIELD: null if target == null else target.actor_id,
		ContractVocabulary.EVENT_OBSERVERS_FIELD: _observers(),
		ContractVocabulary.EVENT_SKILLS_FIRED_FIELD: fired_skill_ids,
		ContractVocabulary.EVENT_CTX_FIELD: ctx,
	}


func _record(verb: String) -> void:
	_history.push_front(verb)
	_history.resize(HISTORY_LEN)
	last_verb_at_tick = Arena.now_tick_of(_actor)


func _gap_ticks() -> int:
	if last_verb_at_tick < 0:
		return 0
	return maxi(0, Arena.now_tick_of(_actor) - last_verb_at_tick)


## Reach for spotting `observed`: sneak and crouch are the observed actor's own
## multipliers on how far *others* can perceive it, so they apply here rather
## than to this actor's own base range.
func _perception_range(observed: Actor = null) -> float:
	if _actor.movement_component == null:
		return DEFAULT_PERCEPTION_RANGE
	var reach := _actor.movement_component.movement_params.perception_range
	if observed != null:
		reach *= observed.perception_multiplier()
	return reach


func _hostiles_in_range() -> int:
	var count := 0
	for peer in _actor.peers():
		var other: Actor = peer
		if (
			other.disposition_kind() == Actor.DISPOSITION_HOSTILE
			and (
				_actor.global_position.distance_to(other.global_position)
				<= _perception_range(other)
			)
		):
			count += 1
	return count


func _observers() -> Array:
	var seen: Array = []
	for peer in _actor.peers():
		var other: Actor = peer
		if _actor.global_position.distance_to(other.global_position) <= _perception_range(other):
			seen.append(other.actor_id)
	return seen


func _incoming_telegraph_tier() -> int:
	for peer in _actor.peers():
		if peer is EnemySquare and (peer as EnemySquare).is_telegraphing_at(_actor):
			return (peer as EnemySquare).current_tier
	return 0


## B3 wires real floors, so this is the floor the player is actually standing on.
func _floor_index() -> int:
	return Arena.floor_index_of(_actor)
