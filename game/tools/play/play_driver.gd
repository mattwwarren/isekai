extends Node

## A scripted stand-in for a player, so a change to how a hit *reads* can be
## reviewed as frames rather than as a description of frames. Presses and
## releases the real input actions on a fixed frame schedule, then dumps a
## tally of everything `EventSink` collected and quits.
##
## Deliberately frame-indexed rather than time-indexed: the capture runs under
## `--fixed-fps`, so a frame number is the only clock that means the same thing
## in the recording as it did in the run.
##
## Lives under the tree root (see `play_main.gd`) so it outlives the scene
## change into `main.tscn`.

## Frame number -> [action name, pressed]. A press and its release are separate
## entries because a held stance (block, the social radial) is a different verb
## from a tapped one.
const _SCHEDULE := {
	30: ["move_right", true],
	75: ["move_right", false],
	85: ["strike", true],
	87: ["strike", false],
	105: ["strike", true],
	107: ["strike", false],
	125: ["dodge", true],
	127: ["dodge", false],
	155: ["observe", true],
	157: ["observe", false],
	# The radial fires on the menu's *release*, so the aim key has to still be
	# down at that frame — releasing it first is how a player cancels.
	175: ["social_menu", true],
	180: ["move_up", true],
	195: ["social_menu", false],
	200: ["move_up", false],
	215: ["social_menu", true],
	220: ["move_right", true],
	235: ["social_menu", false],
	240: ["move_right", false],
	255: ["dodge", true],
	257: ["dodge", false],
	275: ["strike", true],
	277: ["strike", false],
	305: ["jump", true],
	307: ["jump", false],
}
## The turn-based panel owns keyboard input while it is visible. The capture
## still drives the real menu path in that mode, rather than pressing an action
## underneath the panel and letting `PlayerActor` deliberately ignore it.
const _BATTLE_MENU_KEYS := {
	"strike": KEY_1,
	"observe": KEY_2,
	"dodge": KEY_3,
	"block": KEY_4,
	"jump": KEY_5,
	"social_menu": KEY_T,
}
## The old schedule aims the social radial with directions. Preserve that
## readable intent when the turn panel is open by selecting the same four
## wedges in their panel order: up, right, down, left.
const _SOCIAL_MENU_DIRECTION_KEYS := {
	"move_up": KEY_1,
	"move_right": KEY_2,
	"move_down": KEY_3,
	"move_left": KEY_4,
}
## Late enough that every scheduled action has resolved and its cooldown has
## run, so the tally describes a finished run rather than one still in flight.
## Frames the skip key is held for under `--taunt-hold-frame=`: 0.4 s at the capture
## rate, under the 0.8 s hold, so the ring part-fills and the card is not skipped.
const TAUNT_HOLD_FRAMES := 12
const _SKIP_KEY := KEY_ESCAPE
const _REPORT_FRAME := 360
## The capture's own `--fixed-fps` argument, so a frame count derived from a
## millisecond duration divides by the same clock the recording runs on.
const _CAPTURE_FPS := 30
## Room either side of the delay itself for the dim to ramp in, the cut to
## land, and the dim to lift.
const _DEATH_TAIL_MARGIN_FRAMES := 45
## The same tail for an enemy/NPC death fade, so a capture can show the body
## leaving rather than stopping at the killing frame. Sized for the longer of
## the plain fade and the mist dissolve (RFC 0013 B3), so either shows whole.
const _KILL_TAIL_FRAMES := (
	maxi(GameOverFlow.NPC_DEATH_FADE_MS, GameOverFlow.MIST_DISSOLVE_MS) * _CAPTURE_FPS / 1000
	+ _DEATH_TAIL_MARGIN_FRAMES
)
## What `_kill_enemy` deals, as a multiple of the target's `hp_max`, unless
## `--kill-enemy-overkill=` names another. Below `KillingBlow.MIST_OVERKILL_THRESHOLD`,
## so every existing `--kill-enemy-frame=` capture stays a plain fade.
const _DEFAULT_KILL_ENEMY_OVERKILL := 2.0
## The bounded fallback (D-AUTH) for a scripted death whose resolution is
## never observed -- `_death_has_resolved()` stays false for the whole run, so
## nothing ever latches `_death_resolved_at_frame`. 600 frames is 20s @ 30fps,
## comfortably past both the 167-frame forced-quit cutoff the 2026-09-23
## ceiling-recovery report recorded (#338) and the old ~90-frame fixed tail.
## Only ever binds when resolution genuinely never becomes observable -- that
## path also `push_warning`s, so a capture hitting it is never the silent
## normal case.
const _DEATH_RESOLUTION_MAX_WAIT_FRAMES := 600
## The bounded fallback (D-AUTH) for `--bot-meditate-floor=` (#337): the bot's own
## frame budget, so the driver never truncates a capture while the bot is still
## walking to the checkpoint. Nothing here walks; a bot-side failure (it finishes
## with `quit_on_finish`) ends the tree first and reaches the log as the bot's own
## `FULL_RUN_RESULT`, not as this driver's warning. Only binds when no meditation
## is ever observed, and that path `push_warning`s.
const _MEDITATE_MAX_WAIT_FRAMES := FullRunBot.DEFAULT_FRAMES
## Frame-offsets from `_death_frame`, once opted in: press then release each
## downed-panel option so a scripted capture can drive aggress, escape and
## call out the same way it already drives the battle panel -- no existing
## scripted surface reaches them (`full_run_bot.gd`'s bot policy is
## hard-coded to struggle alone; #300). STRUGGLE is scheduled LAST, not in
## `DownedResolver.OPTIONS` contract order: `struggle_chance` defaults to
## 0.35 (`downed_panel_params.gd:27`) and a landed STRUGGLE ends the downed
## state (`downed_resolver.gd:83`), which would close the panel and skip
## every later scheduled press ~35% of the time. The `struggle` variant below
## needs no such ordering: it has no later non-struggle press to skip.
const _DOWNED_OPTION_SCHEDULE := {
	10: [DownedResolver.AGGRESS, true],
	12: [DownedResolver.AGGRESS, false],
	30: [DownedResolver.ESCAPE, true],
	32: [DownedResolver.ESCAPE, false],
	50: [DownedResolver.CALL_OUT, true],
	52: [DownedResolver.CALL_OUT, false],
	70: [DownedResolver.STRUGGLE, true],
	72: [DownedResolver.STRUGGLE, false],
}
## The schedule's own last offset above, kept as its own constant so
## `_report_frame()` can add it without a non-constant dict-max expression.
## Doubles (#338) as the shared poll-start gate `_process()` waits out before
## it starts asking `_death_has_resolved()`, for both this driver's own
## schedule and a bot that owns downed input instead: one shared gate is
## simpler than two, and the cost when a bot owns input is only a few extra
## idle recorded frames, never a correctness difference.
##
## The `struggle` variant is longer than this span; that is harmless: the span
## only starts the resolution poll and sets the fallback's base, and a landed
## struggle that resolves early simply latches earlier.
const _DOWNED_OPTION_SCHEDULE_SPAN_FRAMES := 72
## Frames between a stand and the next scripted kill under `--downings=N`
## (#357), so the stood body is visible on video before it goes down again.
const _REDOWN_GAP_FRAMES := 30
## Frame-offsets from `_death_frame` at which the schedule selects a payer
## before the option scheduled at the next offset (RFC 0007 B2 follow-up,
## #352): a scar is reachable for any body above the scar floor, so this
## makes the schedule pay AGGRESS with a scar in an ordinary capture. A
## skill target is supported by the same hook but not scheduled here by
## default: a bare `--death-frame=` capture never holds one, so scheduling
## it here would be a permanent no-op; the skill leg is exercised directly
## by test_play_driver_capture.gd instead.
const _DOWNED_SOURCE_SCHEDULE := {
	9: ContractLinkChecks.PAID_WITH_SCAR,
}
## Named variant (#366): presses LET_GO instead of the ordinary
## struggle/aggress/escape/call_out sequence, so a scripted capture can show
## B3's fifth answer instead of call-out always winning the race back up.
const _DOWNED_OPTION_SCHEDULE_LET_GO := {
	10: [DownedResolver.LET_GO, true],
	12: [DownedResolver.LET_GO, false],
}
## Named variant (#357): presses STRUGGLE alone, over and over, so a scripted
## capture can show the stand the default schedule never reaches (its call out
## lands first and closes the panel before STRUGGLE's offset). Eight
## press/release pairs, 20 frames apart: at the defaults (`struggle_chance`
## 0.35, `struggle_cost` 10, a 100 ceiling) about ten attempts are affordable,
## and one press fails ~65% of the time, which would leave the body downed and
## block the next downing. `dispatch_action` only presses while the panel is
## open, so every press after a landed struggle is a no-op. Per downing there
## are three outcomes: "stood" (the next downing can be re-armed), "stuck
## downed" (all eight failed: ~3% per seed for downing 1, ~6% for downing 2,
## where D-RATCHET lowers `struggle_chance` to 0.30 and the ceiling is already
## lower; the bounded D-AUTH fallback ends the run with a warning) and "game
## over" (the ceiling became unaffordable: no re-arm, a warning). Deterministic
## per seed (D-AUTH): the rolls come from the authority's own rng.
const _DOWNED_OPTION_SCHEDULE_STRUGGLE := {
	10: [DownedResolver.STRUGGLE, true],
	12: [DownedResolver.STRUGGLE, false],
	30: [DownedResolver.STRUGGLE, true],
	32: [DownedResolver.STRUGGLE, false],
	50: [DownedResolver.STRUGGLE, true],
	52: [DownedResolver.STRUGGLE, false],
	70: [DownedResolver.STRUGGLE, true],
	72: [DownedResolver.STRUGGLE, false],
	90: [DownedResolver.STRUGGLE, true],
	92: [DownedResolver.STRUGGLE, false],
	110: [DownedResolver.STRUGGLE, true],
	112: [DownedResolver.STRUGGLE, false],
	130: [DownedResolver.STRUGGLE, true],
	132: [DownedResolver.STRUGGLE, false],
	150: [DownedResolver.STRUGGLE, true],
	152: [DownedResolver.STRUGGLE, false],
}
## Selected by `--downed-options=` (default: unset, meaning `"default"`).
## `"default"` is `_DOWNED_OPTION_SCHEDULE` itself, not a copy, so an unset
## flag presses exactly what every existing capture always has.
const _DOWNED_OPTION_SCHEDULES := {
	"default": _DOWNED_OPTION_SCHEDULE,
	"let_go": _DOWNED_OPTION_SCHEDULE_LET_GO,
	DownedResolver.STRUGGLE: _DOWNED_OPTION_SCHEDULE_STRUGGLE,
}
## The let_go variant's source-schedule counterpart (#352's hook, reused
## rather than a new payer surface): targets a skill entry one frame before
## the LET_GO press. A no-op through `_target_source_entry` when the body
## holds no skill (no `--hold-skill`), which is what makes the same variant
## serve both acceptance branches -- named skill vs. nothing -- differing
## only in whether `--hold-skill` also ran.
const _DOWNED_SOURCE_SCHEDULE_LET_GO := {
	9: ContractLinkChecks.PAID_WITH_SKILL,
}
## The struggle variant selects no payer: an explicit empty entry, because an
## unknown name falls through to the default scar-targeting schedule, which
## would pay struggle with a scar instead of draining the ceiling.
const _DOWNED_SOURCE_SCHEDULES := {
	"default": _DOWNED_SOURCE_SCHEDULE,
	"let_go": _DOWNED_SOURCE_SCHEDULE_LET_GO,
	DownedResolver.STRUGGLE: {},
}
## The fixture skill `--hold-skill` grants (D-LOAN, D-SEED): shaped like
## `TestSupport.make_skill`, never an `OriginCatalog` rite -- the loan's one
## gated path is `RunState.choose_origin` and stays untouched by this file.
const _HELD_SKILL_FIXTURE_ID := "skill:play-driver-fixture"
## The line `--taunt-frame=` shows (D-TAUNT, RFC 0008 B2): the boss name and text
## of `contract/fixtures/link_message/valid/45_refresh_with_taunt.json`, the
## oracle's recorded line, so the capture renders what a live push would carry.
const _TAUNT_FIXTURE_BOSS_NAME := "Ossery"
const _TAUNT_FIXTURE_TEXT := (
	"So the bravest fell to you. Keep walking down; " + "I have a longer memory than they did."
)
## `--horde=`'s bodies (D-GROUP): one archetype at one speed, so the turn strip
## folds them into a single row. No shipped floor stacks enough of one kind in a
## room to show that, so the capture brings its own.
const _HORDE_ARCHETYPE := "husk"
const _HORDE_SCENE := "res://scenes/enemy_square.tscn"
## Centre-to-centre distance from the player: a ring close enough that every
## member stands in strike range.
const _HORDE_RING_RADIUS_PX := 52.0

var _frame: int = 0
## Frame to kill the local player on, or -1. Opt-in through a user argument so
## the ordinary capture is unchanged: a death is worth recording on its own
## (#83), not worth appending to every future frame dump. Under `--downings=N`
## this is the *current* downing's anchor: `--death-frame=` names the first, and
## `_rearm_for_next_downing()` moves it forward for each later one, so every
## offset-relative schedule above re-bases without a second timeline.
var _death_frame: int = -1
## `--downings=N` (#357): how many scripted downings to run, default 1. A second
## kill cannot be a fixed frame: a kill while the body is still downed is a
## silent no-op (`Actor.take_damage` only downs a body with hp), and when a
## struggle stands the body depends on seeded rolls. So each later downing is
## re-armed from the previous one's observed resolution. The capture's
## `--quit-after` must cover the total (~224 frames for two quick downings).
## D-RATCHET: a downing costs 20 will, then 35, then 50 and will does not
## regenerate on a stand, so 1 and 2 are safe (100 -> 80 -> 45) but a third
## empties will and rolls the hijack-or-death branch: `--downings=3` is no
## longer a pure struggle-ratchet capture. Deliberately not capped here.
var _downings_target: int = 1
## How many scripted kills `_process()` has successfully issued so far.
var _downings_started: int = 0
## Frame to kill the nearest enemy on, or -1. Opt-in for capturing the room's
## non-player fade and persona last-words path.
var _kill_enemy_frame: int = -1
## The multiple of `hp_max` that kill deals (#801): `--kill-enemy-overkill=4`
## one-shots a full-HP hollow above the mist threshold.
var _kill_enemy_overkill := _DEFAULT_KILL_ENEMY_OVERKILL
## The `--bot=` value, or empty for no bot (#338). Arbitrates who owns
## scripted downed-panel input: `full_run_bot.gd` presses
## `request_downed_action` on every frame a body it drives is downed,
## regardless of what this driver schedules, so the two racing the same panel
## was the source of the nondeterminism this ticket fixes (D-INPUT).
var _bot_name: String = ""
## The frame `_death_has_resolved()` first went true, or -1 while still
## waiting. Latched rather than re-read every frame so `_report_frame()` can
## answer from a stable value once observed.
var _death_resolved_at_frame: int = -1
## Whether the current `_death_frame` produced an actual downing. Resolution
## polling is gated on this so a failed scripted kill cannot re-arm the run.
var _death_kill_succeeded: bool = false
## The `--downed-options=` value, or empty for the default schedule (#366).
var _downed_options: String = ""
## Whether `--hold-skill` was passed (#366).
var _hold_skill: bool = false
## Whether `_grant_held_skill()` has already granted the fixture.
var _held_skill_granted: bool = false
## The `--horde=` size, or 0 for no horde.
var _horde_size: int = 0
## Whether `_spawn_horde()` has already spawned it.
var _horde_spawned: bool = false
## Frame to show the taunt card on, or -1. Opt-in, like `--death-frame=`.
var _taunt_frame: int = -1
## Frame to press the card's skip key on, or -1 (`--taunt-hold-frame=`). It is let
## go `TAUNT_HOLD_FRAMES` later, so a capture shows the ring part-filled.
var _taunt_hold_frame: int = -1
## Whether `_show_taunt_card()` has already made its one call.
var _taunt_shown: bool = false
## Frame from which to ask for the account screen (RFC 0010 B2), or -1. Opt-in,
## like `--taunt-frame=`, and asked each frame from there until it has been once.
var _account_frame: int = -1
## Whether `_show_account()` has made its one ask.
var _account_shown: bool = false
## `--floor-name=`'s name for the loaded offline floor, or empty for none.
var _floor_name: String = ""
## The floor whose meditation `--bot-meditate-floor=` (#337) has this capture wait
## for, or -1 for the ordinary tail. Opt-in, and only ever set for a bot that
## walks to the checkpoint: without it a spend capture quits ~45 frames after the
## stand, long before the bot gets there.
var _meditate_floor: int = -1
## The frame the awaited meditation was first observed on, or -1 while waiting.
var _meditated_at_frame: int = -1


func _ready() -> void:
	var requested_meditate_floor := -1
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("--death-frame="):
			_death_frame = argument.trim_prefix("--death-frame=").to_int()
		elif argument.begins_with("--downings="):
			_downings_target = downings_from_argument(argument)
		elif argument.begins_with("--kill-enemy-frame="):
			_kill_enemy_frame = argument.trim_prefix("--kill-enemy-frame=").to_int()
		elif argument.begins_with("--kill-enemy-overkill="):
			_kill_enemy_overkill = kill_enemy_overkill_from_argument(argument)
		elif argument.begins_with("--bot="):
			_bot_name = argument.trim_prefix("--bot=")
		elif argument.begins_with("--downed-options="):
			_downed_options = argument.trim_prefix("--downed-options=")
		elif argument == "--hold-skill":
			_hold_skill = true
		elif argument.begins_with("--horde="):
			_horde_size = argument.trim_prefix("--horde=").to_int()
		elif argument.begins_with("--bot-meditate-floor="):
			requested_meditate_floor = meditate_floor_from_argument(argument)
		elif taunt_frame_from_argument(argument) >= 0:
			_taunt_frame = taunt_frame_from_argument(argument)
		elif taunt_hold_frame_from_argument(argument) >= 0:
			_taunt_hold_frame = taunt_hold_frame_from_argument(argument)
		elif account_frame_from_argument(argument) >= 0:
			_account_frame = account_frame_from_argument(argument)
		elif argument.begins_with("--floor-name="):
			_floor_name = floor_name_from_argument(argument)
	# After the loop: `--bot=` may come on either side of the flag.
	_meditate_floor = meditate_floor_for_bot(requested_meditate_floor, _bot_name)
	if requested_meditate_floor >= 0 and _meditate_floor < 0:
		push_warning(
			(
				"play: --bot-meditate-floor=%d ignored: it needs --bot=full-run (got '%s')"
				% [requested_meditate_floor, _bot_name]
			)
		)
	if _meditate_floor >= 0:
		EventSink.meditate_submitted.connect(_on_meditate_submitted)


## `EventSink` is an autoload and outlives this node.
func _exit_tree() -> void:
	if EventSink.meditate_submitted.is_connected(_on_meditate_submitted):
		EventSink.meditate_submitted.disconnect(_on_meditate_submitted)


## The floor `--bot-meditate-floor=N` names, or -1 for any other argument, a
## malformed or empty value, or a negative one. Pure, so the parse is testable
## without `OS.get_cmdline_user_args()`.
static func meditate_floor_from_argument(argument: String) -> int:
	if not argument.begins_with("--bot-meditate-floor="):
		return -1
	var value := argument.trim_prefix("--bot-meditate-floor=")
	return value.to_int() if value.is_valid_int() and value.to_int() >= 0 else -1


## Whether the capture keeps `requested`: only a bot that walks to the checkpoint
## ever meditates, so any other launch would sit out the whole wait for nothing.
## Pure, for the same reason as the parse above.
static func meditate_floor_for_bot(requested: int, bot_name: String) -> int:
	return requested if _is_full_run_bot(bot_name) else -1


static func _is_full_run_bot(bot_name: String) -> bool:
	return bot_name == GameBootstrap.FULL_RUN_BOT or bot_name == GameBootstrap.STRONGARM_BOT


## The frame `--taunt-frame=N` names, or -1 for any other argument. Pure, so the
## parse is testable without `OS.get_cmdline_user_args()`.
static func taunt_frame_from_argument(argument: String) -> int:
	if not argument.begins_with("--taunt-frame="):
		return -1
	return argument.trim_prefix("--taunt-frame=").to_int()


## The frame `--taunt-hold-frame=N` names, or -1 for any other argument. Pure, for
## `taunt_frame_from_argument`'s reason; the two flags never shadow each other.
static func taunt_hold_frame_from_argument(argument: String) -> int:
	if not argument.begins_with("--taunt-hold-frame="):
		return -1
	return argument.trim_prefix("--taunt-hold-frame=").to_int()


## The skip key's event for `frame`: pressed on `hold_frame`, released
## `TAUNT_HOLD_FRAMES` later, null otherwise (and always null for a negative
## `hold_frame`). Pure, so the schedule is testable without a display.
static func taunt_hold_event_for(frame: int, hold_frame: int) -> InputEventKey:
	if hold_frame < 0:
		return null
	if frame == hold_frame:
		return _key_event(_SKIP_KEY, true)
	if frame == hold_frame + TAUNT_HOLD_FRAMES:
		return _key_event(_SKIP_KEY, false)
	return null


## The frame `--account-frame=N` names, or -1 for any other argument. Pure, for
## `taunt_frame_from_argument`'s reason.
static func account_frame_from_argument(argument: String) -> int:
	if not argument.begins_with("--account-frame="):
		return -1
	return argument.trim_prefix("--account-frame=").to_int()


## The name `--floor-name=<text>` gives, or empty for any other argument. Pure,
## for the same reason. `--floor=` is a different flag: the prefixes differ at
## the `-`.
static func floor_name_from_argument(argument: String) -> String:
	if not argument.begins_with("--floor-name="):
		return ""
	return argument.trim_prefix("--floor-name=").strip_edges()


## The downing count `--downings=N` names, or 1 for any other argument or a
## missing, zero or negative value. Pure, so the parse is testable without
## `OS.get_cmdline_user_args()`.
static func downings_from_argument(argument: String) -> int:
	if not argument.begins_with("--downings="):
		return 1
	var count := argument.trim_prefix("--downings=").to_int()
	return count if count > 0 else 1


## The multiple `--kill-enemy-overkill=X` names, or 2.0 for any other argument
## or a missing, zero or negative value. Pure, like `downings_from_argument`.
static func kill_enemy_overkill_from_argument(argument: String) -> float:
	if not argument.begins_with("--kill-enemy-overkill="):
		return _DEFAULT_KILL_ENEMY_OVERKILL
	var multiple := argument.trim_prefix("--kill-enemy-overkill=").to_float()
	return multiple if multiple > 0.0 else _DEFAULT_KILL_ENEMY_OVERKILL


func _process(_delta: float) -> void:
	_frame += 1
	if _hold_skill and not _held_skill_granted:
		_grant_held_skill()
	if _horde_size > 0 and not _horde_spawned:
		_spawn_horde()
	if _SCHEDULE.has(_frame):
		var action: Array = _SCHEDULE[_frame]
		var name: String = action[0]
		dispatch_action(name, bool(action[1]))
	if _frame == _death_frame:
		_death_kill_succeeded = _kill_player()
		if _death_kill_succeeded:
			_downings_started += 1
	if _death_frame >= 0:
		var since := _frame - _death_frame
		if not _downed_input_owned_by_bot():
			var source_schedule := _source_schedule_for(_downed_options)
			var option_schedule := _option_schedule_for(_downed_options)
			if source_schedule.has(since):
				_select_downed_source(str(source_schedule[since]))
			if option_schedule.has(since):
				var panel := _downed_panel()
				if panel != null and panel.is_open():
					var action: Array = option_schedule[since]
					dispatch_action(action[0], bool(action[1]))
		if (
			_death_kill_succeeded
			and since >= _DOWNED_OPTION_SCHEDULE_SPAN_FRAMES
			and _death_resolved_at_frame < 0
		):
			if _death_has_resolved():
				_death_resolved_at_frame = _frame
				# Before the report check below, so the `resolved + 45` tail
				# never races a downing that is still owed.
				_rearm_for_next_downing(_frame)
	if _frame == _kill_enemy_frame:
		_kill_enemy()
	if _frame == _taunt_frame:
		_show_taunt_card()
	var hold_event := taunt_hold_event_for(_frame, _taunt_hold_frame)
	if hold_event != null:
		Input.parse_input_event(hold_event)
	# From the frame on, not on it: the body may not exist yet on that frame.
	if _account_frame >= 0 and _frame >= _account_frame and not _account_shown:
		_show_account()
	if not _floor_name.is_empty():
		_apply_floor_name()
	if _frame == _report_frame():
		if _death_frame >= 0 and _death_resolved_at_frame < 0:
			push_warning(
				(
					(
						"play: death at frame %d did not resolve within %d frames of its "
						+ "downed schedule ending (reached %d of %d downings)"
					)
					% [
						_death_frame,
						_DEATH_RESOLUTION_MAX_WAIT_FRAMES,
						_downings_started,
						_downings_target
					]
				)
			)
		if _meditate_floor >= 0 and _meditated_at_frame < 0:
			push_warning(
				(
					"play: no meditation on floor %d within %d frames of the capture"
					% [_meditate_floor, _MEDITATE_MAX_WAIT_FRAMES]
				)
			)
		_report()
		get_tree().quit()


func _report_frame() -> int:
	# First: the death's own resolution lands long before the bot reaches the
	# checkpoint, and ending the capture there is the truncation this flag exists to
	# avoid. Same tail as a resolution gets, measured from the observed meditation.
	if _meditate_floor >= 0:
		if _meditated_at_frame >= 0:
			return _meditated_at_frame + _DEATH_TAIL_MARGIN_FRAMES
		return _MEDITATE_MAX_WAIT_FRAMES
	if _death_frame >= 0:
		# Once resolution is actually observed, follow it directly (#338):
		# the tail is the same room-either-side margin the fixed formula used,
		# just measured from the real resolution frame instead of a guess at
		# where it would land. Otherwise fall back to the bounded max wait
		# past the schedule's own span finishing, not the down itself --
		# otherwise a slower ceiling drain can be cut short mid-schedule
		# (#300).
		if _death_resolved_at_frame >= 0:
			return _death_resolved_at_frame + _DEATH_TAIL_MARGIN_FRAMES
		return (
			_death_frame + _DOWNED_OPTION_SCHEDULE_SPAN_FRAMES + _DEATH_RESOLUTION_MAX_WAIT_FRAMES
		)
	if _kill_enemy_frame >= 0:
		return _kill_enemy_frame + _KILL_TAIL_FRAMES
	return _REPORT_FRAME


## `--downings=N` (#357): once a downing has resolved, moves the anchor to a
## fresh kill `_REDOWN_GAP_FRAMES` ahead and clears the resolution latch, so
## `_report_frame()` waits on the next downing (its own bounded D-AUTH wait)
## instead of ending the run at `resolved + 45`. Returns whether it re-armed.
## Refuses when no downing is owed, and, with a warning, when the body is not
## standing: `_death_has_resolved()` is also true at game over, and a kill on a
## downed or dead body does nothing, so the tail ends the run instead.
func _rearm_for_next_downing(resolved_frame: int) -> bool:
	if _downings_started >= _downings_target:
		return false
	var player := _driven_player()
	if player == null:
		push_warning(
			(
				"play: no PlayerActor to re-down after downing %d of %d"
				% [_downings_started, _downings_target]
			)
		)
		return false
	if player.is_game_over or player.is_dead or player.is_downed:
		push_warning(
			(
				"play: body is not standing after downing %d of %d; not re-arming"
				% [_downings_started, _downings_target]
			)
		)
		return false
	_death_frame = resolved_frame + _REDOWN_GAP_FRAMES
	_death_resolved_at_frame = -1
	_death_kill_succeeded = false
	return true


## D-INPUT (#338): whether a bot already presses the downed panel for the body
## this driver would otherwise also press it for. `full_run_bot.gd`'s policy
## is unconditional -- it struggles every frame its body is downed, with no
## knowledge of this driver's own schedule -- so the two must never both be
## live, or the same panel is driven by two independent callers with no
## arbitration between them (the nondeterminism #338 fixes). `dodge_bot.gd`
## never touches downed input, so it is not included here.
func _downed_input_owned_by_bot() -> bool:
	return _is_full_run_bot(_bot_name)


## `--bot-meditate-floor=` (#337): latches the first meditation on the awaited
## floor, so `_report_frame()` can follow it. Only connected when the flag is live.
func _on_meditate_submitted(payload: Dictionary) -> void:
	if int(payload.get("floor", -1)) != _meditate_floor or _meditated_at_frame >= 0:
		return
	_meditated_at_frame = _frame


## Whether the scripted death this run is watching has reached one of its two
## reachable terminal branches (RFC 0007 B3): the body stood back up (never
## reaching game over), or the run itself reached its terminal game-over.
## There is no separate rebirth screen to wait on -- both are readable
## directly off `PlayerActor` state.
func _death_has_resolved() -> bool:
	var player := _driven_player()
	if player == null:
		return false
	if player.is_game_over:
		return true
	return not player.is_downed and not player.is_dead


## Dispatches one scheduled edge through the same surface a player is using.
## Real-time input remains an Input action; an open turn panel receives the
## physical key event that its `_unhandled_input` handler documents.
func dispatch_action(action: String, pressed: bool) -> void:
	var panel := _downed_panel()
	if panel != null and panel.is_open() and DownedResolver.is_option(action):
		Input.parse_input_event(downed_panel_event_for(action, pressed))
		return
	var menu := _battle_action_menu()
	var key := menu_key_for(action, menu != null and menu.is_talk_open())
	if menu != null and menu.is_open() and key != KEY_NONE:
		Input.parse_input_event(menu_event_for(action, pressed, menu.is_talk_open()))
		return
	if pressed:
		Input.action_press(action)
	else:
		Input.action_release(action)


## The scripted-play hook (#352): advances the panel's payer row through the
## same physical cycle key `_unhandled_input` documents, the same number of
## steps a keyboard player would need, so a schedule can reach a scar or a
## held skill before the option it names resolves.
func _select_downed_source(target_kind: String) -> void:
	var panel := _downed_panel()
	if panel == null or not panel.is_open():
		return
	var entries := panel.source_entries()
	var target_entry := _target_source_entry(entries, target_kind)
	if target_entry.is_empty():
		return
	var current_entry := _current_source_entry(panel, entries)
	var steps := (
		(entries.find(target_entry) - entries.find(current_entry) + entries.size()) % entries.size()
	)
	for _i in steps:
		Input.parse_input_event(_key_event(DownedPanel.CYCLE_SOURCE_KEY, true))
		Input.parse_input_event(_key_event(DownedPanel.CYCLE_SOURCE_KEY, false))
	# Once per downing; the panel's keep row resets between downings, so this
	# never toggles itself back off. A no-op while the row is hidden.
	var keep_key := downed_keep_key_for(target_kind)
	if keep_key != KEY_NONE:
		Input.parse_input_event(_key_event(keep_key, true))
		Input.parse_input_event(_key_event(keep_key, false))


## Reads the panel's currently-selected entry back through its own public
## toggle state, rather than a driver-owned index that would have to stay in
## sync with the panel's own reset-on-hide behavior.
static func _current_source_entry(panel: DownedPanel, entries: Array[Dictionary]) -> Dictionary:
	for entry: Dictionary in entries:
		var button := panel.source_button_for(entry)
		if button != null and button.button_pressed:
			return entry
	return entries[0] if not entries.is_empty() else {}


## Pure: which of `entries` answers `target_kind`, or an empty dictionary if
## none does. The ceiling is always `entries[0]`; a scar or a skill is reachable
## only when the panel actually offers one. A skill's id never stands in for a
## payer, so one named "scar" is never the scar.
static func _target_source_entry(entries: Array[Dictionary], target_kind: String) -> Dictionary:
	for entry: Dictionary in entries:
		if DownedResolver.source_of_entry(entry) == target_kind:
			return entry
	return {}


## `--hold-skill` (#366): grants the fixture once the driven player exists,
## offline only -- matches the ticket's own framing, and avoids a locally
## granted skill racing the oracle-owned ledger sync in a connected run.
func _grant_held_skill() -> void:
	if not _hold_skill or _held_skill_granted or OracleLink.is_active():
		return
	var player := _driven_player()
	if player == null:
		return
	if SkillLedger.apply_grant(player.actor_id, _held_skill_fixture()):
		_held_skill_granted = true


## `--taunt-frame=` (D-TAUNT, RFC 0008 B2): shows the fixture line on the driven
## player's card through the same entry point a live push reaches, offline only
## for `--hold-skill`'s reason. The capture is a suppressed launch (`play_main.gd`
## sets `GameBootstrap.suppress_intro`), so the flag is its explicit ask for the
## human-facing card: suppression is lifted right before the one call, and a
## capture without the flag stays suppressed and never freezes.
func _show_taunt_card() -> void:
	if _taunt_frame < 0 or _taunt_shown or OracleLink.is_active():
		return
	var player := _driven_player()
	if player == null:
		return
	var arena := Arena.containing(player)
	if arena == null:
		return
	_taunt_shown = true
	arena.run_taunt.card_suppressed = false
	arena.run_taunt.show_taunt_for(player.actor_id, _TAUNT_FIXTURE_BOSS_NAME, _TAUNT_FIXTURE_TEXT)


## `--account-frame=` (RFC 0010 B2): asks for the shipped paragraph to be offered
## to the driven body, offline only for `--hold-skill`'s reason. The capture is a
## suppressed launch, which auto-dismisses and so holds nothing at boot (R5): the
## ask lifts the auto-dismissal and is the first offer, and the screen opens on
## the authority's next tick if the body stands in the hub. A body that does not
## is warned about, so a capture that cannot show the screen fails loud rather
## than blank. Retried each frame until there is a body to ask for.
func _show_account() -> void:
	if _account_frame < 0 or _account_shown or OracleLink.is_active():
		return
	var player := _driven_player()
	if player == null:
		return
	var arena := Arena.containing(player)
	if arena == null:
		return
	_account_shown = true
	arena.run_account.auto_dismiss = false
	arena.run_account.hold_shipped()
	if arena.is_floor_loaded() and not arena.floor_transitions.is_in_the_hub(player):
		push_warning(
			(
				"play: --account-frame=%d: the body is not in the hub, so no screen opens"
				% _account_frame
			)
		)


## `--floor-name=` (RFC 0010 B2): names the loaded offline floor, for a capture of
## the named surfaces. Re-applied every frame, so a floor rebuilt between the
## death beat and the game-over screen is named again; a document that already
## carries a name is never overwritten. It writes the loaded document only, never
## the oracle's, and never online.
func _apply_floor_name() -> void:
	if _floor_name.is_empty() or OracleLink.is_active():
		return
	var player := _driven_player()
	if player == null:
		return
	var arena := Arena.containing(player)
	if arena == null or not arena.is_floor_loaded():
		return
	if not arena.floor_state.floor_doc.has("name"):
		arena.floor_state.floor_doc["name"] = _floor_name


static func _option_schedule_for(name: String) -> Dictionary:
	return _DOWNED_OPTION_SCHEDULES.get(name, _DOWNED_OPTION_SCHEDULE)


static func _source_schedule_for(name: String) -> Dictionary:
	return _DOWNED_SOURCE_SCHEDULES.get(name, _DOWNED_SOURCE_SCHEDULE)


## Shaped like `TestSupport.make_skill` (D-LOAN, D-SEED) -- not read from
## `OriginCatalog`.
static func _held_skill_fixture() -> Dictionary:
	return {
		"id": _HELD_SKILL_FIXTURE_ID,
		"name": "Borrowed Step",
		"flavor": "The roll that outlasts the swing.",
		"lineage": [],
		"trigger": "dodge_burst",
		"effects":
		[
			{
				"target": "verb.dodge.cooldown_turns",
				"op": "add",
				"value": -1,
				"when": null,
				"duration": "instant",
			}
		],
		"costs": {},
		"decay_class": "normal",
		"provenance":
		{
			"motif_id": "motif:play-driver-fixture",
			"event_ids": ["play:driver"],
			"prompt_hash": "sha256:playdriverfixture000000",
		},
		"proficiency": 0,
	}


## `_horde_size` hostiles of one archetype in a ring around the driven player,
## once it exists. A no-op until then, and whenever the flag is unset.
func _spawn_horde() -> void:
	var player := _driven_player()
	if _horde_size <= 0 or player == null:
		return
	var arena := Arena.containing(player)
	if arena == null:
		return
	for index: int in _horde_size:
		var member: EnemySquare = load(_HORDE_SCENE).instantiate()
		member.actor_id = "enemy:horde:%d" % index
		member.disposition = -1.0
		member.archetype = _HORDE_ARCHETYPE
		arena.actors.add_child(member, true)
		var angle := TAU * float(index) / float(_horde_size)
		member.global_position = (
			player.global_position + Vector2.RIGHT.rotated(angle) * _HORDE_RING_RADIUS_PX
		)
	_horde_spawned = true


func _battle_action_menu() -> BattleActionMenu:
	var menus := get_tree().root.find_children("*", "BattleActionMenu", true, false)
	return null if menus.is_empty() else menus[0] as BattleActionMenu


func _downed_panel() -> DownedPanel:
	var player := _driven_player()
	if player == null:
		return null
	return player.screens.downed_panel()


## The one `PlayerActor` a solo scripted capture drives, or null before one
## exists. Factored out (#338) so `_downed_panel()`, `_kill_player()` and
## `_death_has_resolved()` share one lookup instead of three copies of the
## same tree walk.
func _driven_player() -> PlayerActor:
	var found := get_tree().root.find_children("*", "PlayerActor", true, false)
	if found.is_empty():
		return null
	return found[0]


static func menu_key_for(action: String, social_open := false) -> int:
	if social_open:
		return int(_SOCIAL_MENU_DIRECTION_KEYS.get(action, KEY_NONE))
	return int(_BATTLE_MENU_KEYS.get(action, KEY_NONE))


static func menu_event_for(action: String, pressed: bool, social_open := false) -> InputEventKey:
	return _key_event(menu_key_for(action, social_open), pressed)


static func downed_panel_key_for(option: String) -> int:
	var index := DownedResolver.OPTIONS.find(option)
	return KEY_NONE if index < 0 else KEY_1 + index


static func downed_panel_event_for(option: String, pressed: bool) -> InputEventKey:
	return _key_event(downed_panel_key_for(option), pressed)


## The keep key a scripted body sends after parking the payer row on
## `target_kind` (RFC 0011 B1b, D-INPUT): only a skill is ever named
## on the keep row. Nothing maps to `DownedPanel.BUY_KEY`: a scripted body never
## buys a slot.
static func downed_keep_key_for(target_kind: String) -> int:
	return DownedPanel.KEEP_KEY if target_kind == ContractLinkChecks.PAID_WITH_SKILL else KEY_NONE


static func _key_event(key: int, pressed: bool) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = key
	event.physical_keycode = key
	event.pressed = pressed
	event.echo = false
	return event


## Straight through `take_damage`, not `GameOverFlow.handle_death`, so the capture
## records the same chain a real killing blow takes -- the HP bar emptying
## included. Also credits `ExhaustionComponent` the same way a landed strike
## does (`verb_controller.gd`'s `take_damage` / `credit_damage` pairing), so a
## scripted `--death-frame=` capture now also shows the exhaustion tell (#300,
## B5) instead of skipping it by calling `take_damage` alone.
func _kill_player() -> bool:
	var player := _driven_player()
	if player == null:
		push_warning("play: no PlayerActor to kill at frame %d" % _frame)
		return false
	if player.is_downed or player.is_dead or player.is_game_over:
		return false
	var amount := player.hp_max * 2.0
	player.take_damage(amount, "play:driver")
	player.exhaustion_component.credit_damage(amount, player.hp_max)
	return player.is_downed


## The same real chain against the first hollow on the floor: HP feedback,
## persona last words when applicable, fade or mist, and final cleanup all
## happen in the captured frames.
func _kill_enemy() -> void:
	var found := get_tree().root.find_children("*", "EnemySquare", true, false)
	if found.is_empty():
		push_warning("play: no EnemySquare to kill at frame %d" % _frame)
		return
	var enemy: EnemySquare = found[0]
	enemy.take_damage(enemy.hp_max * _kill_enemy_overkill, "play:driver")


## One line the capture wrapper can grep: total Events plus verb/outcome counts.
func _report() -> void:
	var verbs: Dictionary = {}
	var total: int = 0
	for event: Dictionary in EventSink.events():
		total += 1
		var key: String = "%s/%s" % [str(event.get("verb", "?")), str(event.get("outcome", "?"))]
		verbs[key] = int(verbs.get(key, 0)) + 1
	print("PLAY_EVENTS total=%d verbs=%s" % [total, verbs])
