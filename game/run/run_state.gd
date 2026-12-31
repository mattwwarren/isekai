class_name RunState
extends Node

## The solo run's durable choices. A run is deliberately not a save slot: it
## lives for one process, survives floor changes and death, and starts fresh on
## the next launch. The oracle still owns persistent skills and decay when it
## is configured; this node owns the local sandbox's build experimentation.

signal changed
signal build_changed
signal level_up_ready(level: int)
## Every XP award, as the share of the current level it has filled. Announced
## rather than acted on, exactly as `level_up_ready` is: this node is the
## accumulator every XP source pays into and has no actor list of its own. It no
## longer drives the offer prefetch: that follows a refresh's skill XP
## (`SkillOfferGate`, #1066).
signal experience_changed(level: int, percent: float)
## Fired once per ember spent to answer a call-out (D-EMBER), after `embers`
## has already been decremented. Carries which figure paid, as provenance:
## this build tracks no roster of individually named dead, so `payer` is
## always `EMBER_PAYER` until one exists.
signal ember_spent(actor_id: String, floor: int, payer: String)
## One body's attribute points and placed layer were dropped (RFC 0017 B2): its
## death settle (`AttributePoints.REASON_DEATH`) or its leaving (`REASON_LEFT`).
## Emitted for a body with no entry too. `RunPlacement` listens, so a reborn body
## never keeps an in-flight placement.
signal attribute_points_cleared(actor_id: String, reason: String)
## A credited defeat healed `victor` by `healed` HP, and `wasted` more ran past its
## ceiling; at full HP all of it is wasted. For the bot report (RFC 0021 T1).
signal kill_healed(victor: Actor, healed: float, wasted: float)

const MAX_UPGRADE_LEVEL := 5
const SILVER_TONGUE_UPGRADE_ID := "silver_tongue"
const START_LEVEL := 1
const DEFEAT_XP_BASE := 50
const DEFEAT_XP_FLOOR_STEP := 10
const FLOOR_CLEAR_XP_BASE := 25
## Share of max HP a player recovers on the first credited defeat of a hostile,
## for a floor document that names no `heal_on_kill` of its own — an offline or
## pre-D-HEAL doc. A real floor carries the number, because how much a kill is
## worth is what the descent stops paying as it deepens.
const KILL_HEAL_FRACTION := 1.0
## What one point of a ranked body is worth of the whole defeat XP and of the floor's
## heal (D-HEAL). Apart from each other and from `DefeatRefund.POINT_REFUND_SHARE`, so
## each can be tuned alone.
const POINT_XP_SHARE := 1.0 / 3.0
const POINT_HEAL_SHARE := 1.0 / 3.0
## The one figure `ember_spent` ever names (D-CHORUS is diegesis, not a ledger
## of individuals). Revisit if a later ticket gives the dead distinguishable
## identities.
const EMBER_PAYER := "chorus"
## What one scar cuts off `hp_max`, and the ceiling no scar cuts below. A body
## already at the floor has nothing left a scar could take (D-SACRIFICE).
const SCAR_HP_CUT := 8.0
const SCAR_FLOOR_HP := 20.0
const RUN_EPOCH_KEY := "run_epoch"
const ORIGIN_PENDING_PLAYERS_KEY := "origin_pending_players"
const BODY_SLOTS_KEY := "body_slots"
const ARMED_HANDS_KEY := "armed_hands"
const ATTRIBUTE_POINTS_KEY := "attribute_points"
const PLACED_LAYERS_KEY := "placed_layers"
const LEVEL_UPS_PENDING_KEY := "level_ups_pending"

var run_seed := 0
## Stable for this run so event ids remain retryable, but changes when a new
## run starts so identical actor/tick/sequence tuples cannot collide.
var run_epoch := LinkBuffer.new().epoch()
## The id this run is reported under on the link (D-RUN, RFC 0010 B1):
## `"<link epoch>:<seed>"`, empty offline. Not `run_epoch`, which is the event-id
## epoch and re-mints on its own. The authority's, and not in `snapshot()`.
var run_id := ""
## How many runs this process has started in place of an ended one (`RunRestart`).
## It keeps `run_id` unique when the launch fixes the seed.
var replacement_ordinal := 0
## The deepest floor this run has built, a high-water mark: `current_floor` is
## where the party stands, and a returned run ends in the hub. The authority's.
var deepest_floor := 0
var current_floor := 0
var level := START_LEVEL
var experience := 0
var total_experience := 0
## Level-up picks each body owes (#610): `actor_id -> int`, absent means none.
## Authority-written and spent by `RunLevelUp`; a peer reads only its own key.
var level_ups_pending: Dictionary = {}
var embers := 0
var upgrade_points := 0
var rebirths := 0
var scars := 0
## The First Loan (docs/lore/0001-the-one-truth.md). Who is owed it lives only in
## the per-body map below (`actor_id -> true`, D-BODY): every body's starting
## skill is its own choice, while the authority still owns the answer.
var origin_leaning := ""
var origin_rite := ""
var origin_pending_players: Dictionary = {}
var origin_choices: Dictionary = {}
## Start-of-run offer gates for the authority's own body and for joiners: launch
## config read when a body is armed, never state, and never replicated.
var origin_local_enabled := false
var origin_joiners_enabled := false
var upgrade_levels: Dictionary = {}
var claimed_events: Dictionary = {}
var rewarded_floors: Dictionary = {}
var defeated_actor_ids: Dictionary = {}
## How many times each actor_id has been downed this run (D-RATCHET, RFC 0007
## B4). Run-scoped, not floor-scoped like `defeated_actor_ids`: it survives
## meditation and clears on `start_run()`, or for one body alone through
## `clear_downing_count` when that body is reborn in place mid-run (RFC 0007 B3).
var downing_counts: Dictionary = {}
## Bodies already delivered their taunt this run (D-TAUNT, RFC 0008 B2): the
## oracle resends an armed one on every hello. Authority-written: set on delivery
## (`RunTaunt`), erased per body when its run ends, cleared on `start_run()`. In
## memory only, so a relaunched game may show a still-armed line once more.
var taunts_shown: Dictionary = {}
## The false bottom's answer per body (D-BOTTOM, RFC 0008 B3):
## `actor_id -> {"state", "floor", RunBottom.OFFLINE_KEY}`, written by `RunBottom` on the
## authority and replicated here so a joining peer's screen reads the question
## from it. `offline` is the authority's, so no client reads its own flags (D-JOIN).
var bottom_answers: Dictionary = {}
## The account screen per body (RFC 0010 B2): `actor_id -> {"state", "rotation"}`, plus
## `"text"` while open. Written by `RunAccount` on the authority, replicated here (D-JOIN).
var account_screens: Dictionary = {}
## Each body's skill slots (RFC 0011 B2): `actor_id -> {held,
## unlocked, next_price}`, authority-written from the oracle's refresh and
## replicated here; a peer reads only its own body's key (D-BODY). Absent means
## one held, locked. The rules are `RunSlots`'.
var body_slots: Dictionary = {}
## Each body's armed skills (RFC 0016 B1, proposal D-ARMED): `actor_id -> Array`
## of skill ids in armed order. Written only on the authority, replicated here
## (D-JOIN); a peer's own firing never reads it, since only the authority fires.
## Absent means the body fires every held skill. The rules are `ArmedHand`'s.
var armed_hands: Dictionary = {}
## The attribute points each body's level-ups have awarded (RFC 0017 / 0019 B1,
## #1066): `actor_id -> {ordinal, unspent}`, written only on the authority and
## replicated here (D-JOIN). Clears on `start_run()`, or for one body alone through
## `clear_attribute_points` when that body dies or leaves. Not on `end_run()`: the
## final snapshot serves the game-over screen. The rules are `AttributePoints`'.
var attribute_points: Dictionary = {}
## The placed attribute layer each body last reported (RFC 0017 B2, #1067):
## `actor_id -> {dex, str, wis, cha, con, lck}`, written only on the authority from
## a refresh's `placed` and replicated here. Clears with a body's points
## and on `start_run()`. The rules are `PlacedLayer`'s.
var placed_layers: Dictionary = {}
var active := false
## A run snapshot can outrun the MultiplayerSpawner's player packet by one
## frame. Keep it until that player's local body exists instead of silently
## dropping the only state that arms its starting-skill prompt. Keyed by peer id;
## dropped when that peer goes (`_forget_pending_snapshot_for`).
var _pending_player_snapshots: Dictionary = {}


## Connected before `RunLevelUp`'s own handler (this node comes first in
## `arena.tscn`), so a grant is armed before a level-up's completion sync runs.
func _ready() -> void:
	SkillLedger.skill_granted.connect(_on_skill_granted)


## `with_origin` arms the First Loan for the authority's local body. `allow_joiners`
## separately lets a headless server offer the same per-body choice to clients;
## a server has no local body to show a modal to, but it can still host players.
func start_run(seed: int = 0, with_origin: bool = false, allow_joiners: bool = false) -> void:
	active = true
	run_epoch = LinkBuffer.new().epoch()
	run_seed = seed if seed != 0 else _fresh_seed()
	# On a fresh launch this is effectively a no-op: `GameBootstrap` calls
	# `start_run` before `OracleLink.configure`, so no link epoch exists yet and the
	# id is empty. The bootstrap names the run again once the link is up. A restart
	# on a live link (the next run of the same process) is named here.
	run_id = OracleLink.name_run(run_seed, replacement_ordinal)
	deepest_floor = 0
	current_floor = 0
	level = START_LEVEL
	experience = 0
	total_experience = 0
	level_ups_pending = {}
	if get_parent() is Arena:
		(get_parent() as Arena).run_level_up.reset_for_new_run()
		(get_parent() as Arena).game_over.forget_departed()
	# A first ember and point make the first death/event a choice instead of a
	# soft-lock. Deeper floors replenish both, so dying remains an inconvenience
	# without making the run consequence-free.
	embers = 1
	upgrade_points = 1
	rebirths = 0
	scars = 0
	origin_local_enabled = with_origin and OriginCatalog.is_offerable()
	origin_leaning = ""
	origin_rite = ""
	origin_pending_players = {}
	origin_choices = {}
	origin_joiners_enabled = allow_joiners and OriginCatalog.is_offerable()
	upgrade_levels = {}
	claimed_events = {}
	rewarded_floors = {}
	defeated_actor_ids = {}
	downing_counts = {}
	taunts_shown = {}
	bottom_answers = {}
	account_screens = {}
	body_slots = {}
	armed_hands = {}
	if not attribute_points.is_empty():
		print(AttributePoints.dropped_log_line(attribute_points.size()))
	attribute_points = {}
	placed_layers = {}
	_pending_player_snapshots = {}
	changed.emit()


func is_active() -> bool:
	return active


## Ends the current run without clearing its final snapshot. The snapshot is
## useful to the game-over screen and is replaced wholesale by `start_run()` on
## the next attempt.
##
## True only when this call closed an active run, so whoever reports the end
## reports it once.
func end_run() -> bool:
	if not active:
		return false
	active = false
	changed.emit()
	return true


func on_floor_built(floor: int) -> void:
	current_floor = floor
	deepest_floor = maxi(deepest_floor, floor)
	changed.emit()


func on_floor_clear(floor: int, floor_doc: Dictionary = {}) -> bool:
	if not active or rewarded_floors.has(floor):
		return false
	rewarded_floors[floor] = true
	var reward := 1 + floor / 3
	var miniboss_bonus := 0
	for event: Dictionary in floor_doc.get("events", []):
		if String(event.get("kind", "")) == ContractVocabulary.MINIBOSS_EVENT_KIND:
			miniboss_bonus += 1
	upgrade_points += reward + miniboss_bonus
	embers += 1 + floor / 5 + miniboss_bonus
	add_experience(FLOOR_CLEAR_XP_BASE + floor * DEFEAT_XP_FLOOR_STEP)
	changed.emit()
	return true


## The sandbox's progression is usage-based rather than a fixed skill tree. A
## hostile defeat or a cleared floor fills this meter; crossing a threshold
## queues one sampled upgrade choice for each live body (`RunLevelUp`, #610).
func add_experience(amount: int) -> int:
	if amount <= 0:
		return 0
	var awarded := amount
	total_experience += awarded
	experience += awarded
	while experience >= RunLevelUp.xp_required_for_level(level):
		experience -= RunLevelUp.xp_required_for_level(level)
		level += 1
		level_up_ready.emit(level)
	changed.emit()
	build_changed.emit()
	experience_changed.emit(
		level, float(experience) / float(RunLevelUp.xp_required_for_level(level)) * 100.0
	)
	return awarded


## The authority records each actor once per floor. This is separate from
## `add_experience` so a replicated death, a delayed fade, and a social break
## cannot pay twice, while recurring generated actor ids on later floors can
## still award XP. A fodder room holds several unranked bodies where one stood, so
## each pays its share and the room's total holds (#1217). A ranked body pays by its
## `points` on every floor instead, and never by that head-count too.
func record_defeat(actor_id: String, floor: int, tier := 0, points := 0) -> int:
	var defeat_key := "%d:%s" % [floor, actor_id]
	if actor_id.is_empty() or defeated_actor_ids.has(defeat_key):
		return 0
	defeated_actor_ids[defeat_key] = true
	var amount := DEFEAT_XP_BASE + maxi(0, floor) * DEFEAT_XP_FLOOR_STEP
	amount += maxi(0, int(tier)) * DEFEAT_XP_FLOOR_STEP
	if points > 0:
		amount = roundi(amount * (points * POINT_XP_SHARE))
	elif floor <= LocalFloorGenerator.FODDER_FLOOR_MAX:
		amount = roundi(float(amount) / LocalFloorGenerator.FODDER_HOSTILES_PER_ROOM)
	return add_experience(amount)


## How many times `actor_id` has been downed this run so far (D-RATCHET, RFC
## 0007 B4). 0 until its first downing.
func downing_count(actor_id: String) -> int:
	return int(downing_counts.get(actor_id, 0))


## Records one more downing for `actor_id` and returns its ordinal, counting
## from 1. Not floor-scoped like `record_defeat`: the ratchet counts every
## downing across the whole run.
func record_downing(actor_id: String) -> int:
	var ordinal := downing_count(actor_id) + 1
	downing_counts[actor_id] = ordinal
	return ordinal


## A co-op rebirth starts the reborn body's count over while the party's run —
## and everyone else's count — goes on (D-RATCHET, RFC 0007 B3).
func clear_downing_count(actor_id: String) -> void:
	downing_counts.erase(actor_id)


## One body's attribute points go with the body: its death (`REASON_DEATH`, solo
## and co-op alike, D-DEATH) or its leaving (`REASON_LEFT`). The run's other
## bodies keep theirs. The body's placed layer goes with its points, and
## `attribute_points_cleared` is emitted either way. Logs only when an entry was there.
func clear_attribute_points(actor_id: String, reason: String) -> void:
	var dropped := AttributePoints.forget(attribute_points, actor_id)
	PlacedLayer.clear(placed_layers, actor_id)
	if not dropped.is_empty():
		print(AttributePoints.forgotten_log_line(actor_id, dropped, reason))
	attribute_points_cleared.emit(actor_id, reason)


func _mark_taunt_shown(actor_id: String) -> void:
	taunts_shown[actor_id] = true


func _has_shown_taunt(actor_id: String) -> bool:
	return taunts_shown.has(actor_id)


## One body's run ended and the oracle re-armed its taunt (D-TAUNT): on death from
## `GameOverFlow._settle_one_death`, on return (D-RETURN) beside #396's send.
func _clear_taunt_shown(actor_id: String) -> void:
	taunts_shown.erase(actor_id)


## A hostile's death or successful social neutralisation pays the same usage
## based XP. This stays beside the run ledger so authority and presentation
## cannot drift apart between combat and floor-clear rewards.
func _record_hostile_defeat(
	actor: Actor, floor: int, was_hostile := false, victor: Actor = null
) -> int:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or actor == null:
		return 0
	if (
		actor is PlayerActor
		or (not was_hostile and actor.disposition_kind() != Actor.DISPOSITION_HOSTILE)
	):
		return 0
	var tier := (actor as EnemySquare).tier if actor is EnemySquare else 0
	var points := (actor as EnemySquare).points if actor is EnemySquare else 0
	var gained := record_defeat(actor.actor_id, floor, tier, points)
	if gained <= 0:
		return 0
	print("progress: gained %d XP for defeating %s" % [gained, actor.actor_id])
	_heal_victor(victor, arena, points)
	DefeatRefund.pay(victor, arena.floor_state.floor_doc, points)
	arena._sync_run_state_to_all_players()
	arena.run_level_up._present_level_up_screens()
	return gained


## The kill heals its author, by the share the floor itself sets (D-HEAL). Paid
## from the same once-per-defeat ledger as the XP so a replicated death cannot
## heal twice, and only a player benefits: an enemy finishing an NPC is not a
## kill the run rewards. A ranked body's `points` scale the share.
func _heal_victor(victor: Actor, arena: Arena, points := 0) -> void:
	if not victor is PlayerActor or victor.hp_max <= 0.0:
		return
	var fraction := float(arena.floor_state.floor_doc.get("heal_on_kill", KILL_HEAL_FRACTION))
	if points > 0:
		fraction *= points * POINT_HEAL_SHARE
	var offered := victor.hp_max * fraction
	var restored := minf(victor.hp_max, victor.hp + offered)
	var healed := maxf(0.0, restored - victor.hp)
	kill_healed.emit(victor, healed, offered - healed)
	if restored <= victor.hp:
		return
	victor.hp = restored
	print("progress: %s restored to %.0f HP by the kill" % [victor.actor_id, restored])


## Puts the named resources back to full. The fields are named rather than swept
## because "restored" means a different set at each call site: a firepit gives
## will back, a level-up and a checkpoint rest deliberately do not. Stating them
## at the call site is what keeps that difference readable. The `mana` flag
## restores both the mana and the body pools together; a level-up passes
## `false` for it, because it refunds no pool (proposal D-DEFEATPAY), so only HP
## comes back there.
func _restore(player: PlayerActor, hp := true, mana := true, will := false) -> void:
	if player == null:
		return
	if hp:
		player.hp = player.hp_max
	if mana:
		player.mana_component.reset()
		player.body_component.reset()
	if will:
		player.will = player.will_max


func _arm_origin_for(player: PlayerActor) -> bool:
	var arena := _arena()
	if (
		arena == null
		or not arena.is_multiplayer_authority()
		or not active
		or player == null
		or not OriginCatalog.is_offerable()
	):
		return false
	if _origin_pending_for(player) or _holds_a_skill(player):
		return false
	var local_peer_id := multiplayer.get_unique_id() if multiplayer.has_multiplayer_peer() else 1
	var gate := (
		origin_local_enabled if player.owner_peer_id == local_peer_id else origin_joiners_enabled
	)
	if not gate:
		return false
	origin_pending_players[player.actor_id] = true
	return true


## A body that died keeping nothing is reborn from its origin (D-LOAN, RFC 0007
## B3), so it is owed the First Loan again even though it — or the run — already
## took one. Deliberately skips `_arm_origin_for`'s once-per-run gate, which is
## the join-time rule; everything downstream (the screen, `choose_origin`, the
## remote round trip) already keys off the per-body entry this sets.
func _arm_origin_for_rebirth(player: PlayerActor) -> bool:
	var arena := _arena()
	if (
		arena == null
		or not arena.is_multiplayer_authority()
		or not active
		or player == null
		or not OriginCatalog.is_offerable()
	):
		return false
	origin_pending_players[player.actor_id] = true
	return true


## A body that already holds a skill is not owed the First Loan (D-LOAN,
## D-BODY): a death that kept one is where that body's next life starts
## (D-DEATH, RFC 0007 B3). Asked of each body's own ledger, which is an autoload
## and so survives the scene reload a finished run restarts through — never of
## one run-wide switch whichever death settled last would have written.
func _holds_a_skill(player: PlayerActor) -> bool:
	return not SkillLedger.skills_for(player.actor_id).is_empty()


## The per-body entry the authority armed is the only record of who is owed the
## loan (D-BODY); a body with no entry is not owed one.
func _origin_pending_for(player: PlayerActor) -> bool:
	return player != null and bool(origin_pending_players.get(player.actor_id, false))


func _forget_origin_for(player: PlayerActor) -> void:
	if player == null:
		return
	origin_pending_players.erase(player.actor_id)


## Arms a new grant while the body's hand is under the cap (RFC 0016 B1). The
## signal fires only on the peer that called `apply_grant`, but a loopback
## process also hands it to a client arena, so the authority guard is
## load-bearing. Not gated on `active`, as `RunLevelUp`'s hook is not.
func _on_skill_granted(actor_id: String, skill: Dictionary) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var held := SkillLedger.skills_for(actor_id)
	if ArmedHand.arm_on_grant(armed_hands, actor_id, held, str(skill["id"]), level):
		# Deferred: this runs inside `apply_grant`, before its caller (a loan, a
		# level-up) has finished, and a sync now would carry that half-done state.
		call_deferred("_sync_armed_hand_to", actor_id)


## Resolved by id at call time, so a body freed in between is simply skipped.
func _sync_armed_hand_to(actor_id: String) -> void:
	var arena := _arena()
	if arena == null:
		return
	arena._sync_run_state_to(arena.actor_for_id(actor_id) as PlayerActor)


## Forms `player`'s hand from what it already holds (R3); only
## `FloorSpawner.spawn_player` calls it. Returns whether a hand was formed.
func _seed_armed_for(player: PlayerActor) -> bool:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or player == null:
		return false
	var held := SkillLedger.skills_for(player.actor_id)
	return ArmedHand.seed_carried(armed_hands, player.actor_id, held, level)


## A death keeps only some skills; the hand keeps those, in their old order.
func _prune_armed_for(actor_id: String) -> void:
	ArmedHand.prune(armed_hands, actor_id, SkillLedger.skills_for(actor_id))


func _forget_armed_for(player: PlayerActor) -> void:
	if player == null:
		return
	ArmedHand.forget(armed_hands, player.actor_id)


## Takes the First Loan for one body: one leaning, applied as the first level of
## an ordinary run upgrade, and one borrowed rite granted through
## `SkillLedger.apply_grant` so the authored skill passes the same validation as
## an oracle grant (D-GEN).
func choose_origin(player: PlayerActor, leaning_id: String, rite_id: String) -> bool:
	var arena := _arena()
	if (
		arena == null
		or not arena.is_multiplayer_authority()
		or not active
		or player == null
		or not _origin_pending_for(player)
		or player.is_dead
		or player.is_game_over
	):
		return false
	var leaning := OriginCatalog.leaning_for(leaning_id)
	var rite := OriginCatalog.rite_for(rite_id)
	if leaning.is_empty() or rite.is_empty():
		return false
	var upgrade_id := String(leaning.get("upgrade", ""))
	if RunUpgrades._upgrade_definition(upgrade_id).is_empty():
		push_error("origin: leaning %s names unknown upgrade %s" % [leaning_id, upgrade_id])
		return false
	# The grant first: a rejected skill document must not leave the run holding
	# half a loan, and `apply_grant` is the one place a skill is validated.
	if not SkillLedger.apply_grant(player.actor_id, rite):
		return false
	_apply_upgrade(upgrade_id, player)
	origin_pending_players.erase(player.actor_id)
	if origin_leaning.is_empty():
		origin_leaning = leaning_id
		origin_rite = rite_id
	origin_choices[player.actor_id] = {
		"leaning": leaning_id,
		"rite": rite_id,
	}
	print("origin: %s took %s" % [player.actor_id, OriginCatalog.summary_line(leaning_id, rite_id)])
	arena._sync_run_state_to_all_players()
	changed.emit()
	build_changed.emit()
	return true


## The owner supplies both halves, but the authority checks the sender against
## the body it owns before committing either one. This is the same request shape
## as the level-up flow: the client renders a question, never mutates the run.
@rpc("any_peer", "call_remote", "reliable")
func _request_origin_choice(actor_id: String, leaning_id: String, rite_id: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	print("origin: request from peer %d for %s" % [sender_id, actor_id.left(32).c_escape()])
	var player := arena.actor_for_peer(sender_id)
	if SenderGuard.refuses_claim(player, actor_id, sender_id, "_request_origin_choice"):
		print("origin: peer %d refused, not its character" % sender_id)
		_send_origin_result(sender_id, actor_id, false, "That player does not own this character.")
		return
	var accepted := choose_origin(player, leaning_id, rite_id)
	print("origin: peer %d %s" % [sender_id, "accepted" if accepted else "refused"])
	_send_origin_result(
		sender_id,
		actor_id,
		accepted,
		"That starting skill is no longer available." if not accepted else "",
	)


func _send_origin_result(peer_id: int, actor_id: String, accepted: bool, message: String) -> void:
	if peer_id == multiplayer.get_unique_id() or not _peer_is_connected(peer_id):
		return
	_receive_origin_result.rpc_id(peer_id, peer_id, actor_id, accepted, message, snapshot())


@rpc("authority", "call_remote", "reliable")
func _receive_origin_result(
	target_peer_id: int,
	actor_id: String,
	accepted: bool,
	message: String,
	run_snapshot: Dictionary,
) -> void:
	var arena := _arena()
	if (
		arena == null
		or not multiplayer.has_multiplayer_peer()
		or target_peer_id != multiplayer.get_unique_id()
	):
		return
	var player := _apply_run_snapshot(target_peer_id, run_snapshot, actor_id)
	if player == null:
		push_warning("origin: an answer arrived for a character this client does not have")
		return
	var screen := player._origin_screen()
	if screen != null:
		screen.resolve_choice(accepted, message)


## Gives up one body's loan once it can no longer be taken, so the body stops
## being owed one. Without this a body that goes down while the question is open
## stays pending forever, and every later answer to it is refused -- a decision
## nobody can make rather than a decision nobody made.
func _forgo_origin_for(player: PlayerActor) -> bool:
	if player == null or not origin_pending_players.has(player.actor_id):
		return false
	origin_pending_players.erase(player.actor_id)
	var arena := _arena()
	if arena != null and arena.is_multiplayer_authority():
		print("origin: %s forgone; the body begins with nothing lent" % player.actor_id)
		arena._sync_run_state_to_all_players()
		changed.emit()
		build_changed.emit()
	return true


func choose_event_option(event: Dictionary, choice_id: String, player: PlayerActor) -> bool:
	var event_id := String(event.get("id", ""))
	if not active or event_id.is_empty() or claimed_events.has(event_id):
		return false
	var selected: Dictionary = {}
	for choice: Dictionary in RunUpgrades.event_choices(self, event):
		if String(choice["id"]) == choice_id:
			selected = choice
			break
	if selected.is_empty():
		return false
	var points := int(selected["cost_points"])
	var required_embers := int(selected["cost_embers"])
	if upgrade_points < points or embers < required_embers:
		return false
	upgrade_points -= points
	embers -= required_embers
	claimed_events[event_id] = true
	if String(event.get("kind", "")) == "firepit" and player != null:
		player.hp = player.hp_max
		player.will = player.will_max
		player.mana_component.reset()
		player.body_component.reset()
	if choice_id != RunUpgrades.REST_CHOICE_ID and choice_id != RunUpgrades.LEAVE_CHOICE_ID:
		_apply_upgrade(choice_id, player)
	changed.emit()
	build_changed.emit()
	return true


func is_event_claimed(event_id: String) -> bool:
	return claimed_events.has(event_id)


func snapshot() -> Dictionary:
	return {
		RUN_EPOCH_KEY: run_epoch,
		"run_seed": run_seed,
		"current_floor": current_floor,
		"level": level,
		"experience": experience,
		"total_experience": total_experience,
		LEVEL_UPS_PENDING_KEY: level_ups_pending.duplicate(true),
		"embers": embers,
		"upgrade_points": upgrade_points,
		"rebirths": rebirths,
		"scars": scars,
		"origin_leaning": origin_leaning,
		"origin_rite": origin_rite,
		ORIGIN_PENDING_PLAYERS_KEY: origin_pending_players.duplicate(true),
		"origin_choices": origin_choices.duplicate(true),
		"upgrade_levels": upgrade_levels.duplicate(true),
		"claimed_events": claimed_events.duplicate(true),
		"rewarded_floors": rewarded_floors.duplicate(true),
		"defeated_actor_ids": defeated_actor_ids.duplicate(true),
		"downing_counts": downing_counts.duplicate(true),
		"taunts_shown": taunts_shown.duplicate(true),
		"bottom_answers": bottom_answers.duplicate(true),
		"account_screens": account_screens.duplicate(true),
		BODY_SLOTS_KEY: body_slots.duplicate(true),
		ARMED_HANDS_KEY: armed_hands.duplicate(true),
		ATTRIBUTE_POINTS_KEY: attribute_points.duplicate(true),
		PLACED_LAYERS_KEY: placed_layers.duplicate(true),
		"active": active,
	}


func apply_snapshot(state: Dictionary) -> void:
	if state.is_empty():
		return
	run_epoch = String(state.get(RUN_EPOCH_KEY, run_epoch))
	run_seed = int(state.get("run_seed", run_seed))
	current_floor = int(state.get("current_floor", current_floor))
	level = maxi(START_LEVEL, int(state.get("level", level)))
	experience = maxi(0, int(state.get("experience", experience)))
	total_experience = maxi(0, int(state.get("total_experience", total_experience)))
	level_ups_pending = _adopt_dictionary(state, LEVEL_UPS_PENDING_KEY, level_ups_pending)
	embers = int(state.get("embers", embers))
	upgrade_points = int(state.get("upgrade_points", upgrade_points))
	rebirths = int(state.get("rebirths", rebirths))
	scars = int(state.get("scars", scars))
	origin_leaning = String(state.get("origin_leaning", origin_leaning))
	origin_rite = String(state.get("origin_rite", origin_rite))
	origin_pending_players = _adopt_dictionary(
		state, ORIGIN_PENDING_PLAYERS_KEY, origin_pending_players
	)
	origin_choices = _adopt_dictionary(state, "origin_choices", origin_choices)
	upgrade_levels = _adopt_dictionary(state, "upgrade_levels", upgrade_levels)
	claimed_events = _adopt_dictionary(state, "claimed_events", claimed_events)
	rewarded_floors = _adopt_dictionary(state, "rewarded_floors", rewarded_floors)
	defeated_actor_ids = _adopt_dictionary(state, "defeated_actor_ids", defeated_actor_ids)
	downing_counts = _adopt_dictionary(state, "downing_counts", downing_counts)
	taunts_shown = _adopt_dictionary(state, "taunts_shown", taunts_shown)
	bottom_answers = _adopt_dictionary(state, "bottom_answers", bottom_answers)
	account_screens = _adopt_dictionary(state, "account_screens", account_screens)
	body_slots = _adopt_dictionary(state, BODY_SLOTS_KEY, body_slots)
	armed_hands = _adopt_dictionary(state, ARMED_HANDS_KEY, armed_hands)
	attribute_points = _adopt_dictionary(state, ATTRIBUTE_POINTS_KEY, attribute_points)
	placed_layers = _adopt_dictionary(state, PLACED_LAYERS_KEY, placed_layers)
	active = bool(state.get("active", active))
	changed.emit()
	build_changed.emit()


## A deep copy of `state[key]` when it is a dictionary; a key that is absent
## copies `current`, and anything else leaves `current` as it was.
func _adopt_dictionary(state: Dictionary, key: String, current: Dictionary) -> Dictionary:
	var incoming: Variant = state.get(key, current)
	return (incoming as Dictionary).duplicate(true) if incoming is Dictionary else current


func apply_to_player(player: PlayerActor) -> void:
	if player == null:
		return
	var previous: Dictionary = player.get_meta("run_upgrade_levels", {})
	for definition: Dictionary in RunUpgrades.UPGRADE_DEFS:
		var id := String(definition["id"])
		var level := int(upgrade_levels.get(id, 0))
		var old_level := int(previous.get(id, 0))
		if level != old_level:
			RunUpgrades._apply_upgrade_delta(
				player, String(definition["category"]), level - old_level
			)
	var old_scars := int(player.get_meta("run_scars", 0))
	if scars != old_scars and not ActorAttributes.is_replica(player):
		player.hp_max = maxf(SCAR_FLOOR_HP, player.hp_max - SCAR_HP_CUT * float(scars - old_scars))
		player.hp = minf(player.hp, player.hp_max)
	player.set_meta("run_upgrade_levels", upgrade_levels.duplicate())
	player.set_meta("run_scars", scars)


@rpc("authority", "call_remote", "reliable")
func _present_run_event(
	target_peer_id: int, event: Dictionary, choices: Array, run_snapshot: Dictionary
) -> void:
	var player := _apply_run_snapshot(target_peer_id, run_snapshot)
	if player == null:
		return
	var screen := player.screens.run_event_screen()
	if screen == null:
		return
	screen.open_event(event, choices, player)


@rpc("any_peer", "call_remote", "reliable")
func _request_run_event_choice(actor_id: String, event_id: String, choice_id: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	var pending: Variant = arena._pending_run_events.get(sender_id)
	if player == null or not pending is Dictionary:
		_send_run_event_cancel(sender_id, event_id)
		return
	if SenderGuard.refuses_claim(player, actor_id, sender_id, "_request_run_event_choice"):
		_send_run_event_result(
			sender_id, event_id, false, "That player does not own this character."
		)
		return
	var pending_event: Dictionary = pending as Dictionary
	if String(pending_event.get("event_id", "")) != event_id:
		_send_run_event_cancel(sender_id, event_id)
		return
	var event: Variant = pending_event.get("event", {})
	if not event is Dictionary:
		_send_run_event_cancel(sender_id, event_id)
		return
	var accepted := arena.complete_run_event(event as Dictionary, choice_id, player)
	_send_run_event_result(
		sender_id,
		event_id,
		accepted,
		arena._run_event_refusal(player) if not accepted else "",
	)


func _send_run_event_result(
	peer_id: int, event_id: String, accepted: bool, message: String
) -> void:
	if peer_id == multiplayer.get_unique_id() or not _peer_is_connected(peer_id):
		return
	_receive_run_event_result.rpc_id(peer_id, peer_id, event_id, accepted, message, snapshot())


func _send_run_event_cancel(peer_id: int, event_id: String) -> void:
	if peer_id == multiplayer.get_unique_id() or not _peer_is_connected(peer_id):
		return
	_cancel_run_event.rpc_id(peer_id, peer_id, event_id)


@rpc("authority", "call_remote", "reliable")
func _cancel_run_event(target_peer_id: int, event_id: String) -> void:
	var arena := _arena()
	if arena == null or target_peer_id != multiplayer.get_unique_id():
		return
	var player := arena.actor_for_peer(target_peer_id)
	if player == null:
		return
	var screen := player.screens.run_event_screen()
	if screen != null:
		screen.cancel_event(event_id)


@rpc("authority", "call_remote", "reliable")
func _receive_run_event_result(
	target_peer_id: int,
	event_id: String,
	accepted: bool,
	message: String,
	run_snapshot: Dictionary,
) -> void:
	var player := _apply_run_snapshot(target_peer_id, run_snapshot)
	if player == null:
		return
	_refresh_build(player)
	var screen := player.screens.run_event_screen()
	if screen != null:
		screen.resolve_choice(event_id, accepted, message)


@rpc("authority", "call_remote", "reliable")
func _receive_run_state(target_peer_id: int, run_snapshot: Dictionary) -> void:
	var player := _apply_run_snapshot(target_peer_id, run_snapshot)
	if player == null:
		_pending_player_snapshots[target_peer_id] = run_snapshot.duplicate(true)
		return
	_refresh_build(player)
	# Only here: the check's reply is a run state. An event or level-up answer
	# carries a snapshot too, and says nothing about the choice in flight.
	var screen := player._origin_screen()
	if screen != null:
		screen.reoffer_after_check()


## The spawn packet and a deferred run snapshot may cross on a busy connection.
## Once the owning client has its body, it asks once for the current snapshot so
## a dropped-before-spawn packet cannot hide the starting-skill prompt.
@rpc("any_peer", "call_remote", "reliable")
func _request_run_state() -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	if player != null:
		arena._sync_run_state_to(player)


func _apply_run_snapshot(
	target_peer_id: int, run_snapshot: Dictionary, expected_actor_id := ""
) -> PlayerActor:
	var arena := _arena()
	if arena == null or target_peer_id != multiplayer.get_unique_id():
		return null
	var player := arena.actor_for_peer(target_peer_id)
	if (
		player == null
		or (not expected_actor_id.is_empty() and player.actor_id != expected_actor_id)
	):
		return null
	apply_snapshot(run_snapshot)
	apply_to_player(player)
	arena.run_level_up._reconcile_level_up_screen(player)
	var screen := player._origin_screen()
	if screen != null and not _origin_pending_for(player):
		screen.settle()
	return player


## Drops the snapshot held for a peer that is gone: its body never arrived, and a
## reconnect comes back under a new peer id, so the entry could never apply.
func _forget_pending_snapshot_for(peer_id: int) -> void:
	_pending_player_snapshots.erase(peer_id)


func _apply_pending_snapshot_for(player: PlayerActor) -> void:
	if player == null:
		return
	var pending: Variant = _pending_player_snapshots.get(player.owner_peer_id)
	if not pending is Dictionary:
		return
	_pending_player_snapshots.erase(player.owner_peer_id)
	var applied := _apply_run_snapshot(player.owner_peer_id, pending as Dictionary)
	if applied != null:
		_refresh_build(applied)


func _refresh_build(player: PlayerActor) -> void:
	if player == null:
		return
	var build := player.screens.build_screen()
	if build != null:
		build.refresh()


func _arena() -> Arena:
	return get_parent() as Arena


func _peer_is_connected(peer_id: int) -> bool:
	if not multiplayer.has_multiplayer_peer():
		return false
	if peer_id == multiplayer.get_unique_id():
		return true
	var scene_multiplayer := multiplayer as SceneMultiplayer
	return scene_multiplayer != null and scene_multiplayer.get_peers().has(peer_id)


func build_summary(player: PlayerActor) -> Array[String]:
	var summary: Array[String] = []
	summary.append(
		"Level %d  •  %d/%d XP" % [level, experience, RunLevelUp.xp_required_for_level(level)]
	)
	if not origin_leaning.is_empty():
		summary.append(OriginCatalog.summary_line(origin_leaning, origin_rite))
	if player != null and level_ups_pending.has(player.actor_id):
		summary.append("Choose %d skill offer(s)" % int(level_ups_pending[player.actor_id]))
	for definition: Dictionary in RunUpgrades.UPGRADE_DEFS:
		var level := int(upgrade_levels.get(String(definition["id"]), 0))
		if level > 0:
			summary.append("%s %d/%d" % [definition["name"], level, MAX_UPGRADE_LEVEL])
	if summary.is_empty():
		summary.append("No run upgrades yet")
	if scars > 0:
		summary.append("Scars %d (-%d max HP)" % [scars, scars * 8])
	return summary


func _apply_upgrade(choice_id: String, player: PlayerActor) -> void:
	var current := int(upgrade_levels.get(choice_id, 0))
	if current >= MAX_UPGRADE_LEVEL:
		return
	upgrade_levels[choice_id] = current + 1
	apply_to_player(player)


## A seeded draw stream for `key`, stable across processes and replays: the run
## seed mixed with the key alone, never with a wall clock. Public since B4 —
## `VerbController` draws every red roll and checkpoint onset from it, so the
## authority and every peer replay the same outcomes from the same seed (D-RED).
func rng_for(key: String) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = int((run_seed ^ _stable_hash(key)) & 0x7FFFFFFFFFFFFFFF)
	return rng


func _fresh_seed() -> int:
	return int(Time.get_unix_time_from_system()) ^ Time.get_ticks_msec()  # wall-clock: seed source


func _stable_hash(value: String) -> int:
	var result := 2166136261
	for byte in value.to_utf8_buffer():
		result = int((result ^ int(byte)) * 16777619) & 0x7FFFFFFF
	return result
