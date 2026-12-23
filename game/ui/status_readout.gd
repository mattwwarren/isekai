class_name StatusReadout
extends RefCounted

## The entries and copy behind the status strip (RFC 0018 H2, #1085): one named
## entry per state the local body is in, its remaining turns where it has them,
## a "what it does and what caused it" line, and the begin and reset callouts.
## Static and pure, shaped like `PoolReadout`, so the suite pins it without a
## scene. The strip reads the actor and the `StatusFeed` view each refresh and
## draws what this returns.
##
## It reads only replicated fields plus the owner-only view, so a guest's strip
## and the host's agree (D-AUTH). Exhaustion shows only the checkpoint's name,
## never a number (D-NUMERIC), plus the early cue "Tiring" below woozy; each
## names its cause, a failed red roll, and how to recover (#1171). Every word
## here is a row of the glossary's "The status strip" table (D-PLAIN), which
## the suite reads back against `NAMES`. An opening (RFC 0020 B4) comes from the view
## alone: `OpeningComponent` is authority-only.
## Aura and convert act at fire time or inside one resolution, so they have no
## entry: there is no standing state with turns left to show.

## Key -> {name, begin, detail}. `%s` slots are filled at read time: a verb for
## the streak, a chain, a wrong-verb backlash and a will break, an attribute name
## for a rider. `%d%%` is the streak's discount.
const NAMES := {
	"will_break":
	{
		"name": "Will broken",
		"begin": "Your will broke",
		"detail": "%s, %s.",
	},
	"backlash:panel_shuffle":
	{
		"name": "Scrambled panel",
		"begin": "Backlash: scrambled panel",
		"detail": "Backlash: the verbs on your panel are shuffled.",
	},
	"backlash:verb_substitute":
	{
		"name": "Wrong verb",
		"begin": "Backlash: wrong verb",
		"detail": "Backlash: %s comes out as %s.",
	},
	"backlash:aim_drift":
	{
		"name": "Wide aim",
		"begin": "Backlash: wide aim",
		"detail": "Backlash: your aim drifts off target.",
	},
	"bodily_harm":
	{
		"name": "Bodily harm",
		"begin": "Bodily harm: failed red roll",
		"detail": "A failed red roll can hurt you. Failed red rolls tire you. Meditate to recover.",
	},
	"dark_energy":
	{
		"name": "Dark energy",
		"begin": "Dark energy: failed red roll",
		"detail": "A red verb can backfire. Failed red rolls tire you. Meditate to recover.",
	},
	"steeper_odds":
	{
		"name": "Steeper odds",
		"begin": "Steeper odds: failed red roll",
		"detail": "Red rolls are harder to pass. Failed red rolls tire you. Meditate to recover.",
	},
	"woozy":
	{
		"name": "Woozy",
		"begin": "Woozy: failed red roll",
		"detail":
		"Your next action recovers slower. Failed red rolls tire you. Meditate to recover.",
	},
	"tiring":
	{
		"name": "Tiring",
		"begin": "Tiring: failed red roll",
		"detail": "Failed red rolls tire you. Meditate to recover.",
	},
	"rider:heat":
	{
		"name": "Heat",
		"begin": "Heat: %s lowered",
		"detail": "A heat blow lowered your %s.",
	},
	"rider:chill":
	{
		"name": "Chill",
		"begin": "Chill: %s lowered",
		"detail": "A chill blow lowered your %s.",
	},
	"rider:shock":
	{
		"name": "Shock",
		"begin": "Shock: slowed",
		"detail": "A shock blow slowed you.",
	},
	"opening":
	{
		"name": "Opening",
		"begin": "Opening: strike back",
		"detail":
		"Your next strike on the enemy you answered cannot be dodged, blocked or countered.",
	},
	"streak":
	{
		"name": "Streak",
		"begin": "Streak: %s",
		"detail": "Each repeat of %s costs %d%% less.",
	},
	"chain":
	{
		"name": "Chain open",
		"begin": "Chain open: %s",
		"detail": "%s after %s costs less.",
	},
	"regen:hp":
	{
		"name": "HP regeneration",
		"begin": "HP regeneration begins",
		"detail": "Restores HP on each turn you take.",
	},
	"regen:will":
	{
		"name": "will regeneration",
		"begin": "will regeneration begins",
		"detail": "Restores will on each turn you take.",
	},
	"scar":
	{
		"name": "Scarred",
		"begin": "Scarred: max HP lowered",
		"detail": "Your scars cut max HP for this run.",
	},
}
## The exhaustion checkpoints with an entry, deepest first, and the
## `ExhaustionParams` field each is reached at. Catastrophe rolls as bodily harm.
const CHECKPOINTS := [
	["bodily_harm", "bodily_harm_at"],
	["dark_energy", "dark_energy_at"],
	["steeper_odds", "steeper_odds_at"],
	["woozy", "woozy_at"],
]
const TURN_LEFT := "1 turn left"
const TURNS_LEFT := "%d turns left"
const MORE := "+%d more"
const STREAK_TAIL := "%s ×%d"
const STREAK_ENDED := "Streak ended: %s"
const STREAK_KEY := "streak"
## The early cue below woozy (#1171): not a checkpoint, never rolls.
const TIRING_KEY := "tiring"
const STREAK_DISPLAY_MAX := 999
const STATES := "%d states"
const STATE := "1 state"
const SUMMARY := "%s, +%d more"
## The lines an entry and its "+N more" need: the one constant behind the summary threshold
## (2 x `STATUS_COMPACT_UNIT_PX` = 56 px). 1 would show a lone entry with no cue for the rest.
const COMPACT_MIN_LINES := 2


## Every entry, in strip order: break, backlash, exhaustion (deepest first),
## riders, opening, streak, chain, regen, scar: what the body suffers, then what it
## can use, then the rest. Each is `{key, id, name, tail, detail,
## begin, hue, turns}`; `id` is what the callout diff compares and `turns` is the
## remaining turns of a timed entry (0 for a state with none).
static func entries(actor: Actor, view: Dictionary) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	var turns_taken := int(view.get("turns_taken", 0))
	if actor.is_will_broken():
		rows.append(_will_break(actor))
	_append_backlash(rows, actor, turns_taken)
	_append_exhaustion(rows, actor)
	_append_riders(rows, actor, turns_taken)
	_append_opening(rows, view)
	var verb := str(view.get("streak_verb", ""))
	var streak := int(view.get("streak", 0))
	if not verb.is_empty() and streak >= 1:
		var percent := roundi(VerbMomentumComponent.discount_for(streak) * 100.0)
		var displayed_streak := mini(streak, STREAK_DISPLAY_MAX)
		rows.append(
			_row(
				STREAK_KEY,
				STREAK_KEY + ":" + verb,
				STREAK_TAIL % [verb, displayed_streak],
				[verb, percent],
				[verb]
			)
		)
	for chain: Dictionary in view.get("chains", []):
		var left := int(chain.get("turns_left", 0))
		var to := str(chain.get("to", ""))
		if left > 0:
			var tail := turns_left_text(left)
			var row := _row("chain", "chain:" + to, tail, [to, str(chain.get("from", ""))], [to])
			row["turns"] = left
			rows.append(row)
	for regen: Dictionary in view.get("regens", []):
		var pool := str(regen.get("pool", ""))
		var key := "regen:" + pool
		var left := int(regen.get("turns_left", 0))
		if NAMES.has(key) and left > 0:
			var row := _row(key, key, turns_left_text(left))
			row["hue"] = PoolReadout.hue(StringName(pool))
			row["turns"] = left
			rows.append(row)
	var arena := Arena.containing(actor)
	if arena != null and arena.run_state != null and arena.run_state.scars > 0:
		rows.append(_row("scar", "scar", ""))
	return rows


## The entries the strip has rows for.
static func shown(all: Array[Dictionary]) -> Array[Dictionary]:
	return all.slice(0, UITokens.STATUS_MAX_ENTRIES)


## "+N more" for `hidden` entries past the cap, or "" for none.
static func more_text(hidden: int) -> String:
	return "" if hidden <= 0 else MORE % hidden


## A row's one line: its name, then its tail after a comma when it has one.
static func row_text(entry: Dictionary) -> String:
	var tail := str(entry.get("tail", ""))
	return str(entry["name"]) if tail.is_empty() else "%s, %s" % [entry["name"], tail]


## How the strip lays out `count` entries in `room` px, in the operator's order of
## preference (R-FIT, R7). Pure: the caller measures the room. Returns `{compact,
## summary, shown, hidden}`. At `STATUS_STRIP_MAX_HEIGHT` or more it is the full form
## (up to `STATUS_MAX_ENTRIES` rows). Below that it is compact: one 28 px line per entry,
## all of them when they fit, else as many as leave a line for "+N more". When the room
## cannot hold an entry and that line it is the one summary line, so the strip never
## disappears while a state is active.
static func fit(count: int, room: float) -> Dictionary:
	if count <= 0:
		return {"compact": false, "summary": false, "shown": 0, "hidden": 0}
	if room >= UITokens.STATUS_STRIP_MAX_HEIGHT:
		var full := mini(count, UITokens.STATUS_MAX_ENTRIES)
		return {"compact": false, "summary": false, "shown": full, "hidden": count - full}
	var lines := floori(room / UITokens.STATUS_COMPACT_UNIT_PX)
	if count <= mini(lines, UITokens.STATUS_MAX_ENTRIES):
		return {"compact": true, "summary": false, "shown": count, "hidden": 0}
	if lines >= COMPACT_MIN_LINES:
		var shown := mini(lines - 1, UITokens.STATUS_MAX_ENTRIES)
		return {"compact": true, "summary": false, "shown": shown, "hidden": count - shown}
	return {"compact": true, "summary": true, "shown": 0, "hidden": count}


## The caption lines the compact callout slot may show in `room` px.
static func slot_lines(room: float) -> int:
	return maxi(1, floori((room - UITokens.SPACE_1) / UITokens.STATUS_CAPTION_LINE_PX))


## `entries` most urgent first: timed entries by fewest turns left, ties newest first by
## the `seen` counter (id -> counter when the strip first saw it; a missing id is oldest),
## then entries with no turns, newest first. The input is not mutated.
static func urgent(entries: Array, seen: Dictionary) -> Array[Dictionary]:
	var ordered: Array[Dictionary] = []
	for entry: Dictionary in entries:
		ordered.append(entry)
	ordered.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool:
			var turns_a := int(a.get("turns", 0))
			var turns_b := int(b.get("turns", 0))
			if (turns_a > 0) != (turns_b > 0):
				return turns_a > 0
			if turns_a != turns_b:
				return turns_a < turns_b
			return int(seen.get(a["id"], -1)) > int(seen.get(b["id"], -1))
	)
	return ordered


## The summary line: the most urgent name and how many more, or "N states" when that
## would pass `STATUS_SUMMARY_MAX_CHARS`. `ordered` is `urgent`'s output.
static func summary_text(ordered: Array, count: int) -> String:
	if ordered.is_empty() or count <= 0:
		return ""
	var top := str((ordered[0] as Dictionary)["name"])
	var text := top if count == 1 else SUMMARY % [top, count - 1]
	return text if text.length() <= UITokens.STATUS_SUMMARY_MAX_CHARS else states_text(count)


## "N states" ("1 state" at one), the summary's fallback and the list's header.
static func states_text(count: int) -> String:
	return STATE if count == 1 else STATES % count


static func list_header(count: int) -> String:
	return states_text(count)


## The callout lines for going from `prev_ids` to `now`: a begin line per new id,
## except a downward re-entry (R2, #1171: a callout fires only on an upward move),
## and a reset line for a streak that ended or changed verb. `prev_ids` null is
## the silent baseline (the first refresh after attach).
static func callouts(prev_ids: Variant, now: Array) -> Array[String]:
	var lines: Array[String] = []
	if prev_ids == null:
		return lines
	var before: Array = prev_ids
	var ids: Array = []
	for entry: Dictionary in now:
		ids.append(entry["id"])
	for id: Variant in before:
		var text := str(id)
		if text.begins_with(STREAK_KEY + ":") and not ids.has(text):
			lines.append(STREAK_ENDED % text.substr(STREAK_KEY.length() + 1))
	for entry: Dictionary in now:
		if before.has(entry["id"]) or _is_downward_reentry(str(entry["id"]), before):
			continue
		lines.append(str(entry["begin"]))
	return lines


## Whether a new `id` can only be a fall from above: `tiring` is the lowest
## exhaustion rung, so a new `tiring` beside a checkpoint that was already live
## is meditation (or death) walking exhaustion back down. Every other new id,
## and a first `tiring` from nothing, is upward.
static func _is_downward_reentry(id: String, before: Array) -> bool:
	if id != TIRING_KEY:
		return false
	for checkpoint: Array in CHECKPOINTS:
		if before.has(checkpoint[0]):
			return true
	return false


## The one "N turns left" formatter; `BreakStatus` shares it.
static func turns_left_text(turns: int) -> String:
	return TURN_LEFT if turns == 1 else TURNS_LEFT % turns


static func _will_break(actor: Actor) -> Dictionary:
	var turns := SocialParams.turns_left(
		actor.will_break_until_ms, Arena.now_tick_of(actor), TimelineClock.interval(actor)
	)
	var cause := SocialParams.cause_phrase(actor.will_break_cause, actor.last_social_verb)
	var state := SocialParams.state_phrase(actor.will_break_state)
	var row := _row("will_break", "will_break", turns_left_text(turns), [cause, state])
	row["turns"] = turns
	return row


static func _append_backlash(rows: Array[Dictionary], actor: Actor, turns_taken: int) -> void:
	var key := "backlash:" + actor.active_backlash_op
	var left := actor.active_backlash_until_turn - turns_taken
	if actor.active_backlash_op.is_empty() or not NAMES.has(key) or left <= 0:
		return
	var slots: Array = []
	if actor.active_backlash_op == ContractBacklashChecks.OP_VERB_SUBSTITUTE:
		var data := actor.active_backlash_data
		slots = [str(data.get("from", "")), str(data.get("to", ""))]
	var row := _row(key, key, turns_left_text(left), slots)
	row["turns"] = left
	rows.append(row)


static func _append_exhaustion(rows: Array[Dictionary], actor: Actor) -> void:
	var component := actor.exhaustion_component
	if component == null:
		return
	var any_checkpoint := false
	for checkpoint: Array in CHECKPOINTS:
		if component.current >= float(component.exhaustion_params.get(checkpoint[1])):
			rows.append(_row(checkpoint[0], checkpoint[0], ""))
			any_checkpoint = true
	if not any_checkpoint and component.current >= component.exhaustion_params.tiring_at:
		rows.append(_row(TIRING_KEY, TIRING_KEY, ""))


static func _append_riders(rows: Array[Dictionary], actor: Actor, turns_taken: int) -> void:
	var seen := {}
	for entry: Variant in actor.stat_modifiers:
		var type := RiderMark.type_of(entry)
		var key := "rider:" + type
		if type.is_empty() or not NAMES.has(key) or seen.has(type):
			continue
		seen[type] = true
		var modifier: Dictionary = entry
		var until := int(modifier.get(StatModifiers.ENTRY_UNTIL_TURN_KEY, 0))
		var target := str(modifier.get(StatModifiers.ENTRY_TARGET_KEY, ""))
		var attribute := EffectsSummary.name_for(target)
		var slots: Array = [attribute] if not attribute.is_empty() else []
		var left := maxi(1, until - turns_taken)
		var row := _row(key, key, turns_left_text(left), slots, slots)
		row["turns"] = left
		rows.append(row)


## One entry however many attackers are open (RFC 0020 B4), lasting as long as the
## longest of them. It names no attacker: which one is open is the player's to recall.
static func _append_opening(rows: Array[Dictionary], view: Dictionary) -> void:
	var turns := 0
	for opening: Dictionary in view.get("openings", []):
		turns = maxi(turns, int(opening.get("turns_left", 0)))
	if turns < 1:
		return
	var row := _row("opening", "opening", turns_left_text(turns))
	row["turns"] = turns
	rows.append(row)


## One entry for `key`, with its `detail` and `begin` filled from the slots.
static func _row(
	key: String, id: String, tail: String, detail_slots: Array = [], begin_slots: Array = []
) -> Dictionary:
	var names: Dictionary = NAMES[key]
	return {
		"key": key,
		"id": id,
		"name": str(names["name"]),
		"tail": tail,
		"detail": _fill(str(names["detail"]), detail_slots),
		"begin": _fill(str(names["begin"]), begin_slots),
		"hue": UITokens.INK,
		"turns": 0,
	}


## `template` with its slots filled, or as written when it has none to fill.
static func _fill(template: String, slots: Array) -> String:
	if not template.contains("%"):
		return template
	if slots.is_empty():
		return template.replace("%s", "").replace("%d%%", "").strip_edges()
	return template % slots
