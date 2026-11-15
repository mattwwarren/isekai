class_name RunLevelUp
extends Node

## The level curve and the skill-offer moment: how much XP a level costs, what
## three upgrades a pick offers, and the four RPCs that carry the player's pick
## between the authority and the peer making it. A level-up itself only awards
## attribute points (`AttributePoints`, #1066); `level_ups_pending` is the skill
## offers owed, raised by `skill_offers` (`SkillOfferGate`) once a refresh's skill
## XP makes one due and its body is out of combat.
##
## A flat sibling of `RunState` under `arena.tscn`, reached as
## `arena.run_level_up`, matching every other extracted component's placement.
## The counters it reads and spends — `level`, `experience`, the per-body
## `level_ups_pending` (#610), `upgrade_levels` — stay on `RunState`, which owns
## the run snapshot they travel in. Each body owes its own picks; the rules for
## raising, spending and holding them live here. `add_experience` also stays
## there: it is the accumulator the defeat and floor-clear ledgers pay into, and
## it calls back through here only for the curve, announcing each crossing by
## `level_up_ready`, which awards every live body's points here.
##
## The oracle's offers are tracked here too (#142), on the authority and nowhere
## else: one live offer per actor, the deadlines that bound every leg of it, and
## the canned `RunUpgrades.UPGRADE_DEFS` as the fallback whenever an answer does not come.
## The menu is the only path a player has to spend a pending level-up, so every
## wait here has a stated maximum and something to fall back to; the listening
## wait is clamped to `MIN_LISTENING_WAIT_S`..`MAX_LISTENING_WAIT_S` however the
## host launched (#664). Those waits bound the model only: the pick itself has
## no clock and is never spent for the player (#672). While another body shares
## the run, a body whose menu is open is held instead (`LevelUpPickHolds`). The
## canned menu itself is sampled by `RunUpgrades.level_up_choices`.

const XP_PER_LEVEL := 100
## Starting 100, from 50: each level costs 100 more than the one before it, so a
## level-up is paced by the whole run, not the first two floors (proposal D-LEVELPACE).
const XP_LEVEL_STEP := 100
## How full the current level has to be before an offer is worth asking for
## ahead of time, so a slow answer costs the player nothing.
const PREFETCH_PERCENT := 75.0
## How long an open menu shows the listening panel before giving up on this
## level-up and showing the canned upgrades instead. Live model calls currently
## average about 19 seconds, so 20 seconds made a healthy Oracle look like the
## offline fallback. Prefetching still hides this wait in most level-ups. The
## answer does not arrive on its own: the menu polls for it every
## `OFFER_POLL_INTERVAL_MS` below, because a paused game sends the oracle nothing.
## The listening leg is wall time on purpose, like the two below (D-AUTH): each
## bounds a round trip to the oracle, and on a clock that moves only on decisions
## a player waiting at the menu would wait forever. It bounds the wait for the
## model only, never the player's pick (#672).
## This is the default: `configure_listening_wait` replaces it on the host from
## `--level-up-wait-s` (#664).
##
## The oracle's offer window (`ORACLE_OFFER_DEADLINE_S` once #663 lands; today
## `offer_service.OFFER_DEADLINE_S`, 55 s) must be no larger than this wait minus
## `OFFER_POLL_INTERVAL_MS`, or the game gives up first. The game cannot read the
## oracle's setting, and the clamp floor below is under today's 55 s window: a
## value in 30..53 s makes the game give up first and show canned upgrades,
## keeping the late offer for the next level-up (D-AUTH still holds).
const LISTENING_DEADLINE_MS := 60_000
## The bounds a configured listening wait is clamped to, in whole seconds.
const MIN_LISTENING_WAIT_S := 30
const MAX_LISTENING_WAIT_S := 600
## How long past the listening wait an unanswered request keeps its slot; the
## 300 s that `OFFER_TTL_MS` has always carried beyond the 60 s default wait.
const OFFER_TTL_MARGIN_MS := 300_000
## How often a listening menu asks the oracle for a finished offer (#609). The
## oracle only replies to a frame it is sent, and a paused menu sends none, so
## without this the answer waits for `LISTENING_DEADLINE_MS`. A ready offer
## reaches the menu within this plus one round trip.
const OFFER_POLL_INTERVAL_MS := 2_000
## How long an unanswered request holds an actor's one offer slot. This must
## outlive the Oracle's five-minute default model timeout so a slow valid answer
## can still be cached for the actor's next level-up. The TTL is the listening
## wait plus `OFFER_TTL_MARGIN_MS`, so a longer wait is not abandoned before it
## ends, provided the menu opens within the margin of the request: the TTL runs
## from request time, which for a prefetch precedes the menu opening. Default
## 60 s + 300 s = 360 s; the ceiling is `MAX_LISTENING_WAIT_S` + margin = 900 s.
const OFFER_TTL_MS := LISTENING_DEADLINE_MS + OFFER_TTL_MARGIN_MS
## How long a sent candidate `offer_choice` waits for its grant before the menu
## falls back to canned. The candidate's skill already exists, so the grant is a
## round trip. Without a bound a dropped socket or a skill that fails validation
## would leave the only path to levelling up disabled forever.
const GRANT_TIMEOUT_MS := 20_000
## How long an evolve or fuse pick waits for its grant. The oracle starts the
## model call after the pick, so the bound is the 300 s default
## `ORACLE_MODEL_TIMEOUT_S` the game cannot read, plus 60 s: the same figure as
## the default `OFFER_TTL_MS`. A late grant past it is still reconciled through
## `late_grant_entry`. Hard-coded; it does not follow `--level-up-wait-s`.
const ENTRY_GRANT_TIMEOUT_MS := 360_000
## Why a menu fell back to canned (#671): the `reason=` of its log line. One per
## caller of `_fallback_to_canned`; a caller that shows no canned menu has none.
const REASON_LISTENING_DEADLINE := "listening_deadline"
const REASON_OFFER_EXHAUSTED := "offer_exhausted"
const REASON_GRANT_TIMEOUT := "grant_timeout"
## RFC 0015 B6: an offer whose only choices are entries. The bot takes the canned
## fallback for it, since an entry-only offer is not exhausted and nothing else
## would ever end its wait.
const REASON_ENTRIES_ONLY := "entries_only"
## The `site` a pick guard names in its refusal line, so the line still says
## which RPC refused. One per pick RPC.
const SITE_OFFER_CHOICE := "_request_oracle_offer_choice"
const SITE_ENTRY_CHOICE := "_request_oracle_entry_choice"

# The skill offer's due, latch, retry and stale-refresh state (#1066).
var skill_offers := SkillOfferGate.new()
# `actor_id -> {offer_id, requested_at_ms, listening_until_ms, listening_opened_ms,
# late_offer, presented_offer_id, late_grant_skill_id}`. `offer_id` empty means no
# live request; `listening_opened_ms` is when LISTENING opened (absent: not
# waiting), kept because `listening_until_ms` is zeroed before a fallback reads it;
# `late_offer` is `{offer_id, candidates}` for an answer that arrived
# too late to show and is being kept for this actor's next level-up (A3);
# `presented_offer_id` is the offer whose candidates are on screen right now,
# which is what a pick is checked against. `presented_entries` (RFC 0015 B6) is
# `LevelUpEntries.listed` of that same offer, so an entry pick is checked against
# the entries it was shown with, and `{}` once the offer is cleared.
# `late_grant_skill_id` is the skill a grant-timeout abandoned (see
# `_poll_grant_deadline`), kept so a grant that still lands after the timeout is
# reconciled instead of silently absorbed. `late_grant_entry` is the same record
# for an entry pick, `{kind, ids}`, matched by lineage since its child is unknown.
var _offer_state: Dictionary = {}
# The listening wait and the offer TTL this host runs with. The constants are the
# defaults; `configure_listening_wait` sets both together (#664).
var _listening_deadline_ms := LISTENING_DEADLINE_MS
var _offer_ttl_ms := OFFER_TTL_MS
# `actor_id -> {skill_id, entry, requested_at_ms}` between sending an
# `offer_choice` and the grant landing. `entry` is `{kind, ids}` for an entry pick
# (`skill_id` is then empty), `{}` otherwise.
var _awaiting_oracle_grant: Dictionary = {}
# Wall-clock stamp (D-AUTH) the next listening poll is due at. 0 is due now.
var _next_offer_poll_ms := 0
# `actor_id -> {choices, mode, offer_id}`: the last menu `_render_level_up`
# rendered for a body with no `LevelUpScreen` here (a remote one). It says that
# body's menu is up, and is what a re-present re-sends (R19, R20). Authority-only.
var _presented_menu: Dictionary = {}


## The print line a LISTENING open emits, factored out for the reason
## `OracleLink.hello_log_line` is: a `print()` line's content is otherwise not
## assertable. `prefetched` says the offer was already outstanding at the open.
static func listening_open_log_line(
	actor_id: String, offer_id: String, wait_ms: int, prefetched: bool
) -> String:
	return (
		"level-up: %s listening open offer_id=%s wait_ms=%d source=%s"
		% [actor_id, offer_id, wait_ms, "prefetched" if prefetched else "requested"]
	)


## The print line a canned fallback emits, factored out like
## `listening_open_log_line`. A negative `elapsed_ms` says the fallback ended no
## LISTENING wait, and prints as `none`.
static func canned_fallback_log_line(actor_id: String, reason: String, elapsed_ms: int) -> String:
	return (
		"level-up: %s canned fallback reason=%s elapsed_ms=%s"
		% [actor_id, reason, str(elapsed_ms) if elapsed_ms >= 0 else "none"]
	)


## The grant wait's bound for one pending pick: an entry pick (evolve or fuse) is
## bounded like an offer, a candidate pick keeps `GRANT_TIMEOUT_MS`.
static func grant_timeout_ms(pending: Dictionary) -> int:
	return (
		ENTRY_GRANT_TIMEOUT_MS
		if not Dictionary(pending.get("entry", {})).is_empty()
		else GRANT_TIMEOUT_MS
	)


func _ready() -> void:
	OracleLink.offer_received.connect(_on_offer_received)
	OracleLink.offer_status_received.connect(_on_offer_status)
	OracleLink.skill_xp_received.connect(_on_skill_xp)
	SkillLedger.skill_granted.connect(_on_skill_granted)
	# The sibling by path rather than through `_run_state()`: a parent's
	# `@onready` vars — `Arena.run_state` among them — are assigned only after
	# every child's `_ready()` has already run, so `arena.run_state` is still
	# null at this point.
	var arena := _arena()
	if arena == null:
		return
	var run_state := arena.get_node_or_null("RunState") as RunState
	if run_state != null:
		run_state.level_up_ready.connect(_on_level_up_ready)


## Every deadline this node owns, polled against absolute times rather than
## awaited on Timers — the same shape `Arena._physics_process` polls
## `game_over.death_deadline_ms` with. A per-frame comparison is already exact,
## and it is the only version a suite can test by back-dating the deadline. The
## pick holds run last, once a frame; they have no deadline of their own.
func _physics_process(_delta: float) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var now := Time.get_ticks_msec()  # wall-clock: round-trip (D-AUTH)
	for actor_id: String in _offer_state.keys():
		_poll_offer_deadlines(actor_id, now)
	for actor_id: String in _awaiting_oracle_grant.keys():
		_poll_grant_deadline(actor_id, now)
	_poll_oracle_for_offers(now)
	skill_offers.promote_ready(self)
	LevelUpPickHolds._poll_pick_holds(self)


## While any menu is listening, nudges the oracle on `OFFER_POLL_INTERVAL_MS` so
## an offer that finished while the game was paused is delivered (#609). Runs
## after the deadline loop, so a menu that just gave up listening is not polled
## for. One nudge covers every listening actor: the oracle hands over whatever
## is ready, and `_on_offer_received` routes each by its `offer_id`. An entry
## pick's grant wait polls the same way: an `ack` makes the oracle send the owed
## grant (#1014), and the game otherwise sends no frame while it waits.
func _poll_oracle_for_offers(now: int) -> void:
	if now < _next_offer_poll_ms or not (_any_listening() or _any_awaiting_entry_grant()):
		return
	OracleLink.request_ready_offers()
	_next_offer_poll_ms = now + OFFER_POLL_INTERVAL_MS


func _any_listening() -> bool:
	for state: Dictionary in _offer_state.values():
		if (
			int(state.get("listening_until_ms", 0)) > 0
			and not String(state.get("offer_id", "")).is_empty()
		):
			return true
	return false


func _any_awaiting_entry_grant() -> bool:
	for pending: Dictionary in _awaiting_oracle_grant.values():
		if not Dictionary(pending.get("entry", {})).is_empty():
			return true
	return false


func _poll_offer_deadlines(actor_id: String, now: int) -> void:
	var state: Dictionary = _offer_state[actor_id]
	var listening_until := int(state.get("listening_until_ms", 0))
	if listening_until > 0 and now >= listening_until:
		# The slot stays live on purpose (A4): the answer may still be coming, and
		# a late one is kept for this actor's next level-up rather than thrown
		# away. Only an arrival, a stated choice, or the TTL below releases it.
		state["listening_until_ms"] = 0
		_fallback_to_canned(actor_id, REASON_LISTENING_DEADLINE)
	var offer_id := String(state.get("offer_id", ""))
	if offer_id.is_empty() or now - int(state.get("requested_at_ms", now)) < _offer_ttl_ms:
		return
	print("oracle: offer %s abandoned, no answer within %dms" % [offer_id, _offer_ttl_ms])
	OracleLink.release_offer(offer_id)
	state["offer_id"] = ""


func _poll_grant_deadline(actor_id: String, now: int) -> void:
	var pending: Dictionary = _awaiting_oracle_grant[actor_id]
	# wall-clock: round-trip (D-AUTH)
	if now - int(pending.get("requested_at_ms", now)) < grant_timeout_ms(pending):
		return
	_mark_grant_abandoned(actor_id, String(pending.get("skill_id", "")), pending.get("entry", {}))
	_awaiting_oracle_grant.erase(actor_id)
	_clear_presented_offer(actor_id)
	_fallback_to_canned(actor_id, REASON_GRANT_TIMEOUT)


func _clear_presented_offer(actor_id: String) -> void:
	var state: Dictionary = _offer_state.get(actor_id, {})
	if not state.is_empty():
		state["presented_offer_id"] = ""
		state["presented_entries"] = {}


## Keeps the skill a grant-timeout is about to give up on, so a grant that
## still lands afterwards is recognized as late rather than absorbed with no
## trace (see `_on_skill_granted`).
func _mark_grant_abandoned(actor_id: String, skill_id: String, entry: Dictionary = {}) -> void:
	var state: Dictionary = _offer_state.get(actor_id, {})
	if state.is_empty() or (skill_id.is_empty() and entry.is_empty()):
		return
	state["late_grant_skill_id"] = skill_id
	state["late_grant_entry"] = entry


func _arena() -> Arena:
	return get_parent() as Arena


func _run_state() -> RunState:
	return _arena().run_state


## Returns the amount of XP needed to move from `target_level` to the next
## level. Keeping the curve here makes combat tuning table-driven and easy to
## change without touching the UI or the floor generator.
##
## Static deliberately: `RunState.add_experience` is the accumulator every XP
## award pays into and it must stay callable on a `RunState` with no arena above
## it — `test_first_loan.gd` builds exactly that to read a snapshot back. A
## static curve keeps the tuning in one place without making the accumulator
## depend on a sibling node being in the tree.
static func xp_required_for_level(target_level: int) -> int:
	return XP_PER_LEVEL + maxi(0, target_level - RunState.START_LEVEL) * XP_LEVEL_STEP


func xp_to_next_level() -> int:
	return xp_required_for_level(_run_state().level)


func experience_percent() -> float:
	var required := xp_to_next_level()
	if required <= 0:
		return 0.0
	return float(_run_state().experience) / float(required) * 100.0


func choose_level_up(choice_id: String, player: PlayerActor) -> bool:
	var run_state := _run_state()
	if (
		not run_state.active
		or not has_pending(player)
		or player == null
		or player.is_dead
		or player.is_game_over
	):
		return false
	var selected: Dictionary = {}
	for choice: Dictionary in RunUpgrades.level_up_choices(run_state):
		if String(choice.get("id", "")) == choice_id:
			selected = choice
			break
	if selected.is_empty():
		return false
	if choice_id != RunUpgrades.REST_CHOICE_ID:
		run_state._apply_upgrade(choice_id, player)
	_spend_pending(player.actor_id)
	# A level-up refunds no pool (proposal D-DEFEATPAY): HP only.
	run_state._restore(player, true, false)
	run_state.changed.emit()
	run_state.build_changed.emit()
	return true


func _complete_level_up(player: PlayerActor, choice_id: String) -> bool:
	var arena := _arena()
	if (
		arena == null
		or not arena.is_multiplayer_authority()
		or player == null
		or player.is_dead
		or player.is_game_over
	):
		return false
	if not choose_level_up(choice_id, player):
		return false
	arena._sync_run_state_to_all_players()
	return true


func _present_level_up_screens() -> void:
	var arena := _arena()
	if arena == null:
		return
	if not arena.run_state.active:
		return
	for player in _live_players(arena):
		if has_pending(player):
			_present_one_level_up_screen(player)


## One player's menu, in whichever mode that player's own offer is in. Per
## player rather than once for the arena (A5): each body owes its own picks
## (#610), and two players owing at once can be in different modes — one
## holding a cached answer, one still listening.
func _present_one_level_up_screen(player: PlayerActor) -> void:
	var run_state := _run_state()
	# A menu that is up is one the player is already reading: it is re-sent,
	# never re-decided, since re-deciding would reset a listening wait, mint a new
	# request or drop a pick already sent (R13, R20). A remote body has no screen
	# in reach here, so the marker `_render_level_up` keeps says so instead (R19).
	if _menu_is_up(player):
		_resend_menu(player)
	else:
		var presentation := _offer_presentation(player.actor_id, run_state.level)
		_render_level_up(
			player,
			presentation["choices"],
			int(presentation["mode"]),
			String(presentation["offer_id"]),
		)
	# A second queued level-up gets its request in now, while this menu is still
	# being read. A no-op whenever the menu just opened against a live offer of
	# its own, which is how A4's one-offer-per-actor rule holds without a queue.
	if pending_for(player.actor_id) > 1:
		_maybe_prefetch_offer(player.actor_id, run_state.level + 1)


## Whether `player`'s menu is up. The local screen is the truth for a body that
## has one (Adopted Assumption 9: a death closes it while the pick persists);
## for a remote body it is the menu this authority last rendered for it.
func _menu_is_up(player: PlayerActor) -> bool:
	var screen := player._level_up_screen()
	if screen != null:
		return screen.is_open()
	return _presented_menu.has(player.actor_id)


## Re-sends a remote body's menu as it was last rendered, so a first RPC that
## never landed is healed without re-deciding anything: no offer, deadline or
## window state is touched. A canned menu's choices are recomputed, since another
## body's pick may have moved the shared upgrades since. A local screen is
## already showing its own menu.
func _resend_menu(player: PlayerActor) -> void:
	var menu: Dictionary = _presented_menu.get(player.actor_id, {})
	if player._level_up_screen() != null or menu.is_empty():
		return
	var mode := int(menu["mode"])
	var choices: Array = (
		RunUpgrades.level_up_choices(_run_state())
		if mode == LevelUpScreen.Mode.CANNED
		else menu["choices"]
	)
	_render_level_up(player, choices, mode, String(menu["offer_id"]))


## What this actor's menu should show right now, as `{mode, choices, offer_id}`.
## Has the side effect of spending the cached late answer, or of sending the
## request that the listening panel is going to wait on — deciding what to show
## and arranging for it are the same act.
func _offer_presentation(actor_id: String, level: int) -> Dictionary:
	if not OracleLink.is_active():
		return _canned_presentation()
	var state: Dictionary = _offer_state.get(actor_id, {})
	var late_offer: Dictionary = state.get("late_offer", {})
	if not late_offer.is_empty():
		var late_id := String(late_offer["offer_id"])
		OracleLink.release_offer(late_id)
		state["late_offer"] = {}
		state["presented_offer_id"] = late_id
		state["presented_entries"] = LevelUpEntries.listed(late_offer["candidates"])
		_offer_state[actor_id] = state
		return {
			"mode": LevelUpScreen.Mode.ORACLE,
			"choices": late_offer["candidates"],
			"offer_id": late_id,
		}
	var offer_id := String(state.get("offer_id", ""))
	var prefetched := not offer_id.is_empty()
	if offer_id.is_empty():
		# A1: nothing outstanding when the menu opens, so ask now and wait.
		offer_id = OracleLink.request_offer(actor_id, level, false)
		if offer_id.is_empty():
			return _canned_presentation()
		state["offer_id"] = offer_id
		state["requested_at_ms"] = Time.get_ticks_msec()  # wall-clock: round-trip (D-AUTH)
		state["late_offer"] = {}
		state["presented_offer_id"] = ""
		state["presented_entries"] = {}
	var opened := Time.get_ticks_msec()  # wall-clock: round-trip (D-AUTH)
	state["listening_opened_ms"] = opened
	state["listening_until_ms"] = opened + _listening_deadline_ms
	_offer_state[actor_id] = state
	print(listening_open_log_line(actor_id, offer_id, _listening_deadline_ms, prefetched))
	return {"mode": LevelUpScreen.Mode.LISTENING, "choices": [], "offer_id": offer_id}


func _canned_presentation() -> Dictionary:
	return {
		"mode": LevelUpScreen.Mode.CANNED,
		"choices": RunUpgrades.level_up_choices(_run_state()),
		"offer_id": "",
	}


## Pushes one rendered menu to whichever peer owns `player`: directly when that
## is this peer, over the existing per-peer RPC otherwise. Every mode the menu
## can be in — first open, the oracle's answer, the canned fallback — travels
## through here, so there is one place that knows how a menu reaches a player.
func _render_level_up(player: PlayerActor, choices: Array, mode: int, offer_id: String) -> void:
	var arena := _arena()
	if arena == null:
		return
	# Kept even when nothing can be sent below, so the next present re-sends it.
	if player._level_up_screen() == null:
		_presented_menu[player.actor_id] = {
			"choices": choices.duplicate(true), "mode": mode, "offer_id": offer_id
		}
	var wait_state := ""
	if mode == LevelUpScreen.Mode.LISTENING:
		wait_state = OracleLink.offer_state(offer_id)
	var peer_id := player.owner_peer_id
	if peer_id == multiplayer.get_unique_id():
		var screen := player._level_up_screen()
		if screen != null:
			screen.open(player, choices, mode, offer_id, wait_state)
		return
	if arena.run_state._peer_is_connected(peer_id):
		_present_level_up.rpc_id(
			peer_id, peer_id, choices, arena.run_state.snapshot(), mode, offer_id, wait_state
		)


## Re-renders a menu that is already open in a new mode. Both the oracle's
## answer and every fallback arrive after the player is already reading
## something, so neither may open a menu that is not there.
func _rerender_open_menu(actor_id: String, choices: Array, mode: int, offer_id: String) -> void:
	var arena := _arena()
	if arena == null:
		return
	var player := arena.actor_for_id(actor_id) as PlayerActor
	if player == null:
		return
	var screen := player._level_up_screen()
	# A remote player's screen is not in reach here; the RPC inside
	# `_render_level_up` is what asks it to re-render.
	if screen != null and not screen.is_open():
		return
	_render_level_up(player, choices, mode, offer_id)


## Every leg that can time out ends here, so a player still levels up when the
## oracle does not answer. Every caller supplies the `reason` its log line names
## (#671); the elapsed it reports is the LISTENING wait this fallback ends, and
## `none` for a fallback that ended no wait.
func _fallback_to_canned(actor_id: String, reason: String) -> void:
	var now := Time.get_ticks_msec()  # wall-clock: round-trip (D-AUTH)
	var state: Dictionary = _offer_state.get(actor_id, {})
	var elapsed := -1
	if state.has("listening_opened_ms"):
		elapsed = now - int(state["listening_opened_ms"])
		state.erase("listening_opened_ms")
	_clear_presented_offer(actor_id)
	if skill_offers.on_fallback(self, actor_id, reason):
		return
	print(canned_fallback_log_line(actor_id, reason, elapsed))
	_rerender_open_menu(
		actor_id, RunUpgrades.level_up_choices(_run_state()), LevelUpScreen.Mode.CANNED, ""
	)


@rpc("authority", "call_remote", "reliable")
func _present_level_up(
	target_peer_id: int,
	choices: Array,
	run_snapshot: Dictionary,
	mode: int,
	offer_id: String,
	wait_state: String,
) -> void:
	var player := _run_state()._apply_run_snapshot(target_peer_id, run_snapshot)
	if player == null:
		return
	var screen := player._level_up_screen()
	if screen == null:
		return
	screen.open(player, choices, mode, offer_id, wait_state)


@rpc("any_peer", "call_remote", "reliable")
func _request_level_up_choice(actor_id: String, choice_id: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if sender_id <= 0:
		return
	var player := arena.actor_for_peer(sender_id)
	if SenderGuard.refuses_claim(player, actor_id, sender_id, "_request_level_up_choice"):
		_send_level_up_result(
			sender_id, actor_id, false, "That level-up choice is no longer available."
		)
		return
	var accepted := _complete_level_up(player, choice_id)
	if accepted:
		arena.turn_controller._release_and_join(player, TurnIdleBound.REASON_PICK)
	_send_level_up_result(
		sender_id,
		actor_id,
		accepted,
		"That level-up choice is no longer valid." if not accepted else "",
	)


func _send_level_up_result(peer_id: int, actor_id: String, accepted: bool, message: String) -> void:
	var run_state := _run_state()
	if peer_id == multiplayer.get_unique_id() or not run_state._peer_is_connected(peer_id):
		return
	_receive_level_up_result.rpc_id(
		peer_id, peer_id, actor_id, accepted, message, run_state.snapshot()
	)


@rpc("authority", "call_remote", "reliable")
func _receive_level_up_result(
	target_peer_id: int,
	actor_id: String,
	accepted: bool,
	message: String,
	run_snapshot: Dictionary,
) -> void:
	var player := _run_state()._apply_run_snapshot(target_peer_id, run_snapshot, actor_id)
	if player == null:
		return
	var screen := player._level_up_screen()
	if screen != null:
		screen.resolve_choice(accepted, message)


## A refresh's skill XP for one body (RFC 0017 A2): the gate decides whether an
## offer is due. Authority only, like every offer decision (D-AUTH).
func _on_skill_xp(actor_id: String, skill_xp: Dictionary) -> void:
	var arena := _arena()
	if arena != null and arena.is_multiplayer_authority():
		skill_offers.note(self, actor_id, skill_xp)


## The players a level-up concerns: connected bodies that are neither dead nor
## past their game over. Presentation and prefetch walk the same list so the two
## cannot disagree about who is in the run.
func _live_players(arena: Arena) -> Array[PlayerActor]:
	var players: Array[PlayerActor] = []
	for child in arena.actors.get_children():
		if not child is PlayerActor:
			continue
		var player := child as PlayerActor
		if player.is_dead or player.is_game_over:
			continue
		players.append(player)
	return players


## One live offer per actor (A4). A slot already holding an `offer_id`, or a
## cached answer waiting to be spent, is a request that has already been paid
## for, so repeated firings above the threshold are harmless.
func _maybe_prefetch_offer(actor_id: String, level: int) -> void:
	if not OracleLink.is_active() or actor_id.is_empty():
		return
	var state: Dictionary = _offer_state.get(actor_id, {})
	if not String(state.get("offer_id", "")).is_empty():
		return
	if not (state.get("late_offer", {}) as Dictionary).is_empty():
		return
	var offer_id := OracleLink.request_offer(actor_id, level, true)
	if offer_id.is_empty():
		return
	state["offer_id"] = offer_id
	state["requested_at_ms"] = Time.get_ticks_msec()  # wall-clock: round-trip (D-AUTH)
	state["listening_until_ms"] = 0
	state.erase("listening_opened_ms")
	state["late_offer"] = state.get("late_offer", {})
	state["presented_offer_id"] = state.get("presented_offer_id", "")
	_offer_state[actor_id] = state


func _on_offer_received(
	offer_id: String, actor_id: String, offered: Array, exhausted: bool, entries: Dictionary
) -> void:
	# The entries join the candidates here, so the menu, the late cache and the
	# prefetched path all see one list (RFC 0015 B6).
	var candidates := LevelUpEntries.merge(offered, entries)
	var state: Dictionary = _offer_state.get(actor_id, {})
	if String(state.get("offer_id", "")) != offer_id:
		# Not this peer's offer, or one already abandoned. `OracleLink`'s own
		# unknown-id guard has already logged anything genuinely unattributable.
		return
	state["offer_id"] = ""
	var was_listening := int(state.get("listening_until_ms", 0)) > 0
	state["listening_until_ms"] = 0
	if exhausted:
		# A real answer with nothing in it, so there is nothing to cache for later
		# either: the canned upgrades own this case outright.
		OracleLink.release_offer(offer_id)
		if was_listening:
			_fallback_to_canned(actor_id, REASON_OFFER_EXHAUSTED)
		return
	if was_listening:
		# The candidates are on screen now; the pick is checked against
		# `presented_offer_id`, not the wire correlation, so the slot frees here.
		state["presented_offer_id"] = offer_id
		state["presented_entries"] = LevelUpEntries.listed(candidates)
		state.erase("listening_opened_ms")
		OracleLink.release_offer(offer_id)
		_rerender_open_menu(actor_id, candidates, LevelUpScreen.Mode.ORACLE, offer_id)
		return
	print("oracle: offer %s cached late for next level-up" % offer_id)
	state["late_offer"] = {"offer_id": offer_id, "candidates": candidates}


## Re-renders a menu still LISTENING for `offer_id`, which reads the status from
## `OracleLink`'s cache (RFC 0012 A10, D-WALL). Presentation only: the stamp is a
## flag here, no clock is read, and a menu that has fallen back or been answered
## no longer matches, so a late status never clobbers it.
func _on_offer_status(offer_id: String, actor_id: String, _state: String) -> void:
	var slot: Dictionary = _offer_state.get(actor_id, {})
	if String(slot.get("offer_id", "")) != offer_id or int(slot.get("listening_until_ms", 0)) <= 0:
		return
	_rerender_open_menu(actor_id, [], LevelUpScreen.Mode.LISTENING, offer_id)


## The oracle pick. `call_local` and invoked the same way from every peer: there
## is no synchronous result to short-circuit, because the menu closes on the
## grant rather than on the click. The authority guard is the first statement
## rather than a consequence of a client's own bookkeeping being empty.
@rpc("any_peer", "call_local", "reliable")
func _request_oracle_offer_choice(actor_id: String, offer_id: String, skill_id: String) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	if _vetted_pick_player(arena, actor_id, offer_id, SITE_OFFER_CHOICE) == null:
		return
	OracleLink.send_offer_choice(offer_id, skill_id)
	_awaiting_oracle_grant[actor_id] = {
		"skill_id": skill_id,
		"entry": {},
		"requested_at_ms": Time.get_ticks_msec(),  # wall-clock: round-trip (D-AUTH)
	}


## An entry pick (RFC 0015 B6): the evolve or fuse the second pick named. It is
## checked against the entries this body was shown, `presented_entries`, and not
## against the candidates. A pick that fails the shape or the listing is dropped
## with no frame and no state change, and logged by `refusal_line`.
@rpc("any_peer", "call_local", "reliable")
func _request_oracle_entry_choice(
	actor_id: String, offer_id: String, kind: String, ids: Array
) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var sender_id := multiplayer.get_remote_sender_id()
	if _vetted_pick_player(arena, actor_id, offer_id, SITE_ENTRY_CHOICE) == null:
		return
	var listed: Dictionary = (_offer_state.get(actor_id, {}) as Dictionary).get(
		"presented_entries", {}
	)
	if not LevelUpEntries.well_formed(kind, ids) or not LevelUpEntries.is_listed(listed, kind, ids):
		print(LevelUpEntries.refusal_line(kind, ids, sender_id))
		return
	OracleLink.send_offer_choice(offer_id, "", LevelUpEntries.choice_frame(kind, ids))
	_awaiting_oracle_grant[actor_id] = {
		"skill_id": "",
		"entry": {"kind": kind, "ids": ids.duplicate()},
		"requested_at_ms": Time.get_ticks_msec(),  # wall-clock: round-trip (D-AUTH)
	}


## The guard both pick RPCs share (D-AUTH): the sender's own body, the id it
## named, a live body, no grant already awaited, and the offer on screen. Returns
## the body or `null` on any refusal. Each handler keeps its own authority check
## as its first statement; `site` names the refusing RPC in the log line.
func _vetted_pick_player(
	arena: Arena, actor_id: String, offer_id: String, site: String
) -> PlayerActor:
	var sender_id := multiplayer.get_remote_sender_id()
	var player: PlayerActor = (
		arena.actor_for_peer(sender_id) if sender_id > 0 else arena.actor_for_id(actor_id)
		as PlayerActor
	)
	if SenderGuard.refuses_claim(player, actor_id, sender_id, site):
		return null
	if player.is_dead or player.is_game_over:
		return null
	# A leg's bound is stamped once (#610): this handler is `any_peer`, so it may
	# not refresh a grant wait already running, and an empty id names no presented
	# offer however empty this actor's own bookkeeping happens to be.
	if offer_id.is_empty() or _awaiting_oracle_grant.has(actor_id):
		return null
	# Defends a stale click: the menu the player clicked must be the one whose
	# candidates are currently on screen for that actor.
	if (
		String((_offer_state.get(actor_id, {}) as Dictionary).get("presented_offer_id", ""))
		!= offer_id
	):
		return null
	return player


## `skill_granted` fires only on the peer that called `apply_grant`, which is
## the authority (D-AUTH) — exactly where this bookkeeping has to live.
##
## A grant can also arrive after its own grant bound (`grant_timeout_ms`) gave up on it (the
## oracle round trip is not bounded the way the wait for it is). That grant
## still lands in `SkillLedger` unconditionally, so it is reconciled here
## through the same completion path a timely grant takes rather than left to
## silently outrun `RunState`'s view of the run (A3's late-offer precedent,
## applied to the grant leg): `_finish_level_up` spends a second pick this body
## owes if one is queued, never below zero and never another body's, or — if
## none is — still emits the state sync so the extra skill is visibly accounted
## for.
func _on_skill_granted(actor_id: String, skill: Dictionary) -> void:
	var skill_id := String(skill.get("id", ""))
	var pending: Dictionary = _awaiting_oracle_grant.get(actor_id, {})
	# An entry pick's child id is unknown at pick time, so it is matched by lineage.
	var is_current_grant := (
		String(pending.get("skill_id", "")) == skill_id
		or LevelUpEntries.grant_completes(pending.get("entry", {}), skill)
	)
	var state: Dictionary = _offer_state.get(actor_id, {})
	var late_entry: Dictionary = state.get("late_grant_entry", {})
	var is_late_grant := (
		not is_current_grant
		and (
			(not skill_id.is_empty() and String(state.get("late_grant_skill_id", "")) == skill_id)
			or LevelUpEntries.grant_completes(late_entry, skill)
		)
	)
	if not is_current_grant and not is_late_grant:
		return
	if is_late_grant:
		state["late_grant_skill_id"] = ""
		state["late_grant_entry"] = {}
	var arena := _arena()
	if arena == null:
		return
	_finish_level_up(arena.actor_for_id(actor_id) as PlayerActor)


## The oracle leg's completion. The canned path spends its pending level-up
## inside `choose_level_up`; an oracle pick spends it here instead, when the
## grant actually lands, which is what the ticket means by the menu closing on
## the grant rather than on the click. The answer is an input here too (D-ORDER),
## not at the click, so a held body stays protected through the grant wait.
func _finish_level_up(player: PlayerActor) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or player == null:
		return
	var run_state := arena.run_state
	_awaiting_oracle_grant.erase(player.actor_id)
	_clear_presented_offer(player.actor_id)
	if _spend_pending(player.actor_id):
		arena.turn_controller._release_and_join(player, TurnIdleBound.REASON_OFFER)
	# A level-up refunds no pool (proposal D-DEFEATPAY): HP only.
	run_state._restore(player, true, false)
	run_state.changed.emit()
	run_state.build_changed.emit()
	# Closes this body's menu through the existing run-state sync once it owes
	# nothing more, including a remote one, which never sees `skill_granted` of
	# its own; every peer reconciles only its own body's count.
	arena._sync_run_state_to_all_players()
	_present_next_pick(player)


## A body that still owes a pick after one is spent gets a menu for the next
## one; the spent one's panel is still on screen because
## `_reconcile_level_up_screen` closes a body's menu only when that body owes
## nothing more.
func _present_next_pick(player: PlayerActor) -> void:
	if not has_pending(player):
		return
	var presentation := _offer_presentation(player.actor_id, _run_state().level)
	_rerender_open_menu(
		player.actor_id,
		presentation["choices"],
		int(presentation["mode"]),
		String(presentation["offer_id"]),
	)


func _reconcile_level_up_screen(player: PlayerActor) -> void:
	if player == null or has_pending(player):
		return
	_presented_menu.erase(player.actor_id)
	var screen := player._level_up_screen()
	if screen != null:
		screen.close()


## The picks `actor_id`'s body owes (#610). Each body owns its own count, so one
## player's pick never spends, closes or freezes another's.
func pending_for(actor_id: String) -> int:
	var arena := _arena()
	if arena == null or arena.run_state == null:
		return 0
	return int(arena.run_state.level_ups_pending.get(actor_id, 0))


func has_pending(player: PlayerActor) -> bool:
	return player != null and pending_for(player.actor_id) > 0


## The run crossed a level: every live body, a downed one included, is awarded
## attribute points of its own (R2). A body that joins later is owed nothing for a
## crossing it missed (R4). No menu, no pick: the skill offer is `skill_offers`'.
func _on_level_up_ready(_level: int) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return
	var ledger := _run_state().attribute_points
	for player in _live_players(arena):
		var entry := AttributePoints.award(ledger, player.actor_id)
		print(AttributePoints.award_log_line(player.actor_id, entry))


func _grant_pending(actor_id: String) -> void:
	var counts := _run_state().level_ups_pending
	counts[actor_id] = int(counts.get(actor_id, 0)) + 1


## Spends one of `actor_id`'s owed picks, never below zero, and returns whether
## one was owed. The marker survives while a pick is still owed (Adopted
## Assumption 15): a canned click's next menu is rebuilt by the peer itself, with
## no render here.
func _spend_pending(actor_id: String) -> bool:
	var counts := _run_state().level_ups_pending
	var owed := int(counts.get(actor_id, 0))
	if owed > 1:
		counts[actor_id] = owed - 1
	else:
		counts.erase(actor_id)
		_presented_menu.erase(actor_id)
	return owed > 0


func _release_offers(state: Dictionary) -> void:
	var late_offer: Dictionary = state.get("late_offer", {})
	var offer_ids := [String(state.get("offer_id", "")), String(late_offer.get("offer_id", ""))]
	for offer_id: String in offer_ids:
		if not offer_id.is_empty():
			OracleLink.release_offer(offer_id)


## A departing body takes its own level-up state with it (R3): its owed picks,
## its marker, its offer slot (releasing both of its ids in `OracleLink`), its
## grant wait and its attribute points. A rejoin is a new body: the actor id is the
## connection's peer id (#499), so the entry could not be matched again.
func _forget_body(actor_id: String) -> void:
	var owed := pending_for(actor_id)
	if owed > 0:
		print("level-up: %s left with %d unspent pick(s); dropped" % [actor_id, owed])
	_run_state().level_ups_pending.erase(actor_id)
	_presented_menu.erase(actor_id)
	_awaiting_oracle_grant.erase(actor_id)
	_release_offers(_offer_state.get(actor_id, {}))
	_offer_state.erase(actor_id)
	skill_offers.forget(actor_id)
	_run_state().clear_attribute_points(actor_id, AttributePoints.REASON_LEFT)


## Sets how long a menu listens for the oracle, from the host's
## `--level-up-wait-s` (#664): clamped to `MIN_LISTENING_WAIT_S`..
## `MAX_LISTENING_WAIT_S`, with the offer TTL derived as that wait plus
## `OFFER_TTL_MARGIN_MS`. Clamps in seconds, before `* 1000`, so a huge argument
## cannot overflow. Called once, on the authority, at host start.
func configure_listening_wait(wait_s: int) -> void:
	_listening_deadline_ms = clampi(wait_s, MIN_LISTENING_WAIT_S, MAX_LISTENING_WAIT_S) * 1000
	_offer_ttl_ms = _listening_deadline_ms + OFFER_TTL_MARGIN_MS
	print(
		(
			"level-up: listening wait %dms, offer ttl %dms (wait + %dms margin)"
			% [_listening_deadline_ms, _offer_ttl_ms, OFFER_TTL_MARGIN_MS]
		)
	)


## Clears authority-local level-up state when the run is replaced. Outstanding
## offers belong to the old run, so release their correlations before dropping
## the offer table; any local menu is reconciled after the pending counts reset,
## and every pick hold ends with the picks it was held for (R5).
func reset_for_new_run() -> void:
	var arena := _arena()
	for state: Dictionary in _offer_state.values():
		_release_offers(state)
	_offer_state.clear()
	_awaiting_oracle_grant.clear()
	_next_offer_poll_ms = 0
	_presented_menu.clear()
	skill_offers.reset()
	if arena == null:
		return
	for child in arena.actors.get_children():
		if child is PlayerActor:
			_reconcile_level_up_screen(child as PlayerActor)
			if arena.turn_controller != null:
				arena.turn_controller._release_pick_hold(
					child as PlayerActor, TurnIdleBound.REASON_HOLD_ENDED
				)
