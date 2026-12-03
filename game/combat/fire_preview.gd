class_name FirePreview
extends RefCounted

## RFC 0016 B3 (D-HOLD, D-PREDICT): what the next unheld press would fire, shown on the
## battle panel and the touch surface. A presentation prediction. The authority decides
## what fires (D-AUTH); this only reads the same selection it runs.
##
## The authority calls `EffectInterpreter.select_fired`, the same matcher, order and mana
## gate that `effective_spec` uses. Its own UI reads that selection live. A remote guest's
## event window is empty, so its UI reads the authority's replicated selection (#1121).
##
## `why` (#1172) says why a held skill did not fire, for the local player's own body only
## (D-SELF): a read-only classifier over `select_fired`'s own inputs, never a second copy of
## its loop. The wording is in `docs/glossary.md` under "Fire preview wording" (D-PLAIN).
##
## `fit_line` (#1190) keeps that full wording wherever it fits, and on a tight line falls back
## to a short word per reason with the count leading, so the reason is never the part a clip
## cuts. It changes only the words shown, never what fires (D-PREDICT).

## The reason codes a row carries, in `REASON_TEXT`'s order.
const NOT_ARMED := "not_armed"
const NO_MANA := "no_mana"
const NEXT_TURN := "next_turn"
const NOT_YET := "not_yet"
## What the screen says for each reason. "pattern" and "motif" are retired words (D-PLAIN),
## so the fourth reads "trigger".
const REASON_TEXT := {
	NOT_ARMED: "not armed",
	NO_MANA: "not enough mana",
	NEXT_TURN: "fires next turn",
	NOT_YET: "trigger not met yet",
}
## Appended to the not-yet text when exactly one verb completes the trigger.
const NEEDS_FORMAT := ", needs %s"
## One row: the skill's name, then its reason.
const ROW_FORMAT := "%s: %s"
## The count of rows past the first, on the one-line preview.
const MORE_FORMAT := "+%d more"
## Between the preview and the first reason; the status line's separator.
const WHY_SEP := "  •  "
## #1190: the short word for each reason, for a line too tight for `REASON_TEXT` (D-PLAIN).
const SHORT_TEXT := {
	NOT_ARMED: "unarmed",
	NO_MANA: "no mana",
	NEXT_TURN: "next turn",
	NOT_YET: "not yet",
}
## The short not-yet text when the row names the one verb that completes the trigger.
const SHORT_NEEDS_FORMAT := "needs %s"
## The count of rows past the first, leading the short segment.
const COUNT_FORMAT := "+%d"
## Between the count and the first short row.
const COUNT_SEP := " · "


## One publisher per body. Refresh only when the matcher or mana gate inputs
## change, then replace the replicated snapshot only if its contents changed.
class Publisher:
	var _event_count := -1
	var _last_event: Variant
	var _ledger: Array
	var _armed_ids: Variant
	var _mana := INF
	var _motif_revision := -1

	func refresh(player: PlayerActor) -> void:
		var events := EventSink.events()
		var last_event: Variant = null if events.is_empty() else events[-1]
		var armed_ids: Variant = ArmedHand.armed_ids_for(player)
		if (
			_event_count == events.size()
			and is_same(_last_event, last_event)
			and is_same(_ledger, SkillLedger.skills)
			and _armed_ids == armed_ids
			and _mana == player.mana_component.current
			and _motif_revision == MotifCatalog.mined_revision
		):
			return
		_event_count = events.size()
		_last_event = last_event
		_ledger = SkillLedger.skills
		_armed_ids = armed_ids
		_mana = player.mana_component.current
		_motif_revision = MotifCatalog.mined_revision
		var preview := FirePreview._authority_read(player)
		if preview != player.fire_preview:
			player.fire_preview = preview


## Reads the set the next unheld press would fire for `actor`:
## `{"ids": Array, "names": Array, "mana": float}`, in armed order. Pure: it writes no
## gate-fail stamp, so calling it does not change what the authority reports.
static func read(actor: Actor) -> Dictionary:
	if available(actor):
		if ActorAttributes.is_replica(actor):
			return (actor as PlayerActor).fire_preview.duplicate(true)
		return _authority_read(actor)
	return {"ids": [], "names": [], "mana": 0.0}


static func _authority_read(actor: Actor) -> Dictionary:
	var selection := EffectInterpreter.select_fired(actor)
	var names: Array = []
	for skill: Dictionary in selection["skills"]:
		names.append(str(skill.get("name", skill.get("id", ""))))
	return {"ids": selection["ids"], "names": names, "mana": selection["mana_cost"]}


## The one-line preview text. Held: nothing fires and no skill mana is paid. Unheld: the
## fired names and their summed mana, or "fires: none".
static func line(preview: Dictionary, holding: bool) -> String:
	if holding:
		return "HOLD: no skill fires, no skill mana"
	var names: Array = preview.get("names", [])
	if names.is_empty():
		return "fires: none"
	return "fires: %s (mana %.0f)" % [", ".join(names), float(preview.get("mana", 0.0))]


## Offline and the host can read the event window directly. A guest shows its
## own body's preview once the first authoritative snapshot has arrived.
static func available(actor: Actor) -> bool:
	if actor == null:
		return false
	if not ActorAttributes.is_replica(actor):
		return true
	var player := actor as PlayerActor
	return player != null and player.is_local_player() and not player.fire_preview.is_empty()


## Why each held skill that will not fire on the next unheld press did not, as rows
## `{"id", "name", "reason", "verb", "text"}` in hold order: armed skills in armed order, then
## held-but-unarmed skills in ledger order. One reason per skill. A skill that fires steadily
## has no row (the `fires:` text names it); one the last move just completed reads
## `NEXT_TURN`. `verb` is the one verb that completes a not-yet trigger when `with_verb` and the
## matcher can tell, else "". Pure: it writes nothing on the actor, and `select_fired` stays the
## ground truth for what fires. `[]` unless `actor` is the local player's own body (D-SELF):
## the listen-server host holds every body, so `available` alone would let it read a guest's.
static func why(actor: Actor, with_verb := false) -> Array:
	if not _may_read_why(actor):
		return []
	var held := SkillLedger.skills_for(actor.actor_id)
	var armed := ArmedHand.fireable(actor, held)
	var fired: Array = EffectInterpreter.select_fired(actor)["ids"]
	var rows: Array = []
	var armed_ids: Array = []
	for skill: Dictionary in armed:
		armed_ids.append(str(skill["id"]))
		var row := _armed_row(actor, skill, fired, with_verb)
		if not row.is_empty():
			rows.append(row)
	for skill: Dictionary in held:
		if not armed_ids.has(str(skill["id"])):
			rows.append(_row(skill, NOT_ARMED, ""))
	return rows


## The preview line with the first reason beside it, and the count of the rest: `line` and
## `WHY_SEP` and the first row's text, then ` +N more`. While holding, or with no row, it is
## exactly `line`.
static func line_with_why(preview: Dictionary, holding: bool, rows: Array) -> String:
	var base := line(preview, holding)
	if holding or rows.is_empty():
		return base
	var out := base + WHY_SEP + str((rows[0] as Dictionary)["text"])
	if rows.size() > 1:
		out += " " + MORE_FORMAT % (rows.size() - 1)
	return out


## #1190: one row in its short form, `name: short`. A not-yet row with a verb reads
## `needs <verb>`. A row with no known reason keeps its own `text`.
static func short_text(row: Dictionary) -> String:
	var reason := str(row.get("reason", ""))
	if not SHORT_TEXT.has(reason):
		return str(row.get("text", ""))
	var verb := str(row.get("verb", ""))
	var said: String = SHORT_TEXT[reason]
	if reason == NOT_YET and verb != "":
		said = SHORT_NEEDS_FORMAT % verb
	return ROW_FORMAT % [str(row.get("name", "")), said]


## #1190 (D-PLAIN, D-PREDICT): the preview line fitted to `avail` pixels, where `measure` maps a
## string to its width. The first that fits of: the full `line_with_why`; the line, then the
## count and the first short row (`fires: …  •  +N · name: short`); then that segment first
## (`+N · name: short  •  fires: …`), returned even when it does not fit, so a tail clip eats
## the `fires:` part and never the count or the reason. One row carries no count. While
## holding, with no row, or with no valid `measure` it is exactly `line_with_why`.
static func fit_line(
	preview: Dictionary, holding: bool, rows: Array, avail: float, measure: Callable
) -> String:
	var full := line_with_why(preview, holding, rows)
	if holding or rows.is_empty() or not measure.is_valid():
		return full
	if float(measure.call(full)) <= avail:
		return full
	var segment := short_text(rows[0] as Dictionary)
	if rows.size() > 1:
		segment = COUNT_FORMAT % (rows.size() - 1) + COUNT_SEP + segment
	var base := line(preview, holding)
	var count_first := base + WHY_SEP + segment
	if float(measure.call(count_first)) <= avail:
		return count_first
	return segment + WHY_SEP + base


## Every row's text, one per line, for the preview's tooltip; "" with no row.
static func why_tooltip(rows: Array) -> String:
	var lines := PackedStringArray()
	for row: Dictionary in rows:
		lines.append(str(row["text"]))
	return "\n".join(lines)


static func _may_read_why(actor: Actor) -> bool:
	if not actor is PlayerActor or not actor.is_inside_tree():
		return false
	return (
		(actor as PlayerActor).is_local_player()
		and not ActorAttributes.is_replica(actor)
		and EffectInterpreter.may_apply_skills(actor.actor_id)
	)


## The row for an armed skill, or {} when it fires steadily.
static func _armed_row(
	actor: Actor, skill: Dictionary, fired: Array, with_verb: bool
) -> Dictionary:
	if fired.has(str(skill["id"])):
		if EffectInterpreter.trigger_matched_before_newest(actor, skill):
			return {}
		return _row(skill, NEXT_TURN, "")
	if EffectInterpreter.trigger_matches(actor, skill):
		return _row(skill, NO_MANA, "")
	var verb := EffectInterpreter.completing_verb(actor, skill) if with_verb else ""
	return _row(skill, NOT_YET, verb)


static func _row(skill: Dictionary, reason: String, verb: String) -> Dictionary:
	var name := str(skill.get("name", skill.get("id", "")))
	var said: String = REASON_TEXT[reason]
	if verb != "":
		said += NEEDS_FORMAT % verb
	return {
		"id": str(skill["id"]),
		"name": name,
		"reason": reason,
		"verb": verb,
		"text": ROW_FORMAT % [name, said],
	}
