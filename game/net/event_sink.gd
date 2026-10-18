extends Node

## Where B1's Events land. Everything is validated against the same contract the
## oracle validates against on the way in, because drift between the two sides
## has to be loud at the moment it happens rather than at the CI matrix diff.

## Fires once per accepted event, after it is durably in the ring and before any
## eviction can trim it — never for a rejected one. `OracleLink` is what listens:
## this signal is the whole mechanism by which events flow up to the oracle.
signal event_submitted(event: Dictionary)

## Fires once per accepted death (C4). Not kept in the ring: a death is a single
## fact the oracle acts on once, not a window anything replays.
signal death_submitted(payload: Dictionary)

## Fires once per accepted downing (D-DOWNED). Kept out of the ring for the same
## reason a death is.
signal downed_submitted(payload: Dictionary)

## Fires once per accepted downed panel resolution (D-DOWNED). Kept out of the
## ring for the same reason a downing is.
signal panel_resolved_submitted(payload: Dictionary)

## Fires once per accepted meditation (#143). Not kept in the ring either: it is a
## single fact about the world, not a verb the motif window replays.
signal meditate_submitted(payload: Dictionary)

## Fires once per accepted return (D-RETURN, RFC 0008 B3): a body that walked
## back up and ended its run alive. Kept out of the ring for the reason a death is.
signal returned_submitted(payload: Dictionary)

## Fires once per accepted run end (D-RUN, RFC 0010 B1): the party's run closed,
## by every body dying or by the last body coming back up. Kept out of the ring
## for the reason a death is. The payload carries no `epoch`: the link stamps its
## own on the way out.
signal run_ended_submitted(payload: Dictionary)

## Fires once per accepted `world_shaped` frame (RFC 0012 B9, an RFC 0012
## proposal): a `shape` effect's report of the cells it wrote. Kept out of the
## ring: it is a fact about the world, not a verb the motif window replays. The
## payload carries no `epoch`: the link stamps its own on the way out.
signal world_shaped_submitted(payload: Dictionary)

const RING_SIZE := 256
## The fields unique to a `world_shaped` link payload (RFC 0012 proposal).
const WORLD_SHAPED_FLOOR_FIELD := "floor"
const WORLD_SHAPED_CELL_COUNT_FIELD := "cell_count"

var _events: Array = []


func submit(event: Dictionary) -> bool:
	var errors: Array = ContractLoader.validate("event", event)
	if not errors.is_empty():
		push_error("event: %s rejected: %s" % [str(event.get("id", "?")), str(errors)])
		return false
	print("event: %s %s %s" % [event["actor"], event["verb"], event["outcome"]])
	_events.append(event)
	event_submitted.emit(event)
	if _events.size() > RING_SIZE:
		_events = _events.slice(_events.size() - RING_SIZE)
	return true


## A body that fell, on its way up the link. Validated here for the same reason
## an event is: drift between the two sides has to be loud at the moment it
## happens rather than at the CI matrix diff.
func submit_death(payload: Dictionary) -> bool:
	var errors: Array = ContractLoader.validate(ContractLinkChecks.TYPE_DEATH, payload)
	if not errors.is_empty():
		push_error("death: %s rejected: %s" % [str(payload.get("actor", "?")), str(errors)])
		return false
	print(death_log_line(payload))
	death_submitted.emit(payload)
	return true


## A body that emptied its HP and went down rather than dying (D-DOWNED), on its
## way up the link. Validated here for the same reason a death is.
func submit_downed(payload: Dictionary) -> bool:
	var errors: Array = ContractLoader.validate(ContractLinkChecks.TYPE_DOWNED, payload)
	if not errors.is_empty():
		push_error("downed: %s rejected: %s" % [str(payload.get("actor", "?")), str(errors)])
		return false
	print(
		(
			"downed: %s downed by %s (downing #%s)"
			% [payload["actor"], payload["downed_by"], payload.get("downing_ordinal", "?")]
		)
	)
	downed_submitted.emit(payload)
	return true


## One panel option a downed body took, on its way up the link (D-DOWNED).
## Validated here for the same reason a downing is.
func submit_panel_resolved(payload: Dictionary) -> bool:
	var errors: Array = ContractLoader.validate(ContractLinkChecks.TYPE_PANEL_RESOLVED, payload)
	if not errors.is_empty():
		push_error(
			"panel_resolved: %s rejected: %s" % [str(payload.get("actor", "?")), str(errors)]
		)
		return false
	print(panel_resolved_log_line(payload))
	panel_resolved_submitted.emit(payload)
	return true


## A player meditated at a checkpoint, on its way up the link (#143). Validated
## here for the same reason a death is: drift between the two sides has to be
## loud at the moment it happens rather than at the CI matrix diff.
func submit_meditate(payload: Dictionary) -> bool:
	var errors: Array = ContractLoader.validate(ContractLinkChecks.TYPE_MEDITATE, payload)
	if not errors.is_empty():
		push_error("meditate: %s rejected: %s" % [str(payload.get("actor", "?")), str(errors)])
		return false
	print("meditate: %s floor %s" % [payload["actor"], str(payload.get("floor", "?"))])
	meditate_submitted.emit(payload)
	return true


## A body that walked back up out of the Descent, on its way up the link
## (D-RETURN, RFC 0008 B3). Validated here for the same reason a death is.
func submit_returned(payload: Dictionary) -> bool:
	var errors: Array = ContractLoader.validate(ContractLinkChecks.TYPE_RETURNED, payload)
	if not errors.is_empty():
		push_error("returned: %s rejected: %s" % [str(payload.get("actor", "?")), str(errors)])
		return false
	print("returned: %s deepest floor %s" % [payload["actor"], str(payload["deepest_floor"])])
	returned_submitted.emit(payload)
	return true


## The run closed, on its way up the link (D-RUN, RFC 0010 B1). Validated here
## for the same reason a death is. `run_ended` requires an `epoch` and the link
## owns the real one (it stamps it at enqueue, so a resend carries the identical
## value), so the validation reads the payload with a stand-in that is never sent.
func submit_run_ended(payload: Dictionary) -> bool:
	var errors: Array = ContractLoader.validate(
		ContractLinkChecks.TYPE_RUN_ENDED, payload.merged({"epoch": "stand-in"})
	)
	if not errors.is_empty():
		push_error("run_ended: %s rejected: %s" % [str(payload.get("run", "?")), str(errors)])
		return false
	print(run_ended_log_line(payload))
	run_ended_submitted.emit(payload)
	return true


## A `shape` effect's cells, on their way up the link (RFC 0012 B9, an RFC 0012
## proposal). Validated here for the same reason a death is. `epoch` is optional
## on this frame, so unlike `run_ended` the payload needs no stand-in.
func submit_world_shaped(payload: Dictionary) -> bool:
	var errors: Array = ContractLoader.validate(ContractLinkChecks.TYPE_WORLD_SHAPED, payload)
	if not errors.is_empty():
		push_error(
			(
				"world_shaped: %s rejected: %s"
				% [str(payload.get(ContractVocabulary.EVENT_ACTOR_FIELD, "?")), str(errors)]
			)
		)
		return false
	print(world_shaped_log_line(payload))
	world_shaped_submitted.emit(payload)
	return true


## The print line `submit_world_shaped` emits, factored out for the same reason
## `death_log_line` is.
func world_shaped_log_line(payload: Dictionary) -> String:
	return (
		"link_world_shaped: actor=%s floor=%d damage_type=%s cell_count=%d t_ticks=%d"
		% [
			payload[ContractVocabulary.EVENT_ACTOR_FIELD],
			payload[WORLD_SHAPED_FLOOR_FIELD],
			payload[ContractVocabulary.DAMAGE_TYPE_FIELD],
			payload[WORLD_SHAPED_CELL_COUNT_FIELD],
			payload[ContractVocabulary.EVENT_TICKS_FIELD],
		]
	)


## The print line `submit_run_ended` emits, factored out for the same reason
## `death_log_line` is.
func run_ended_log_line(payload: Dictionary) -> String:
	return (
		"link_run_ended: run=%s reason=%s deepest_floor=%d actors=%s"
		% [payload["run"], payload["reason"], payload["deepest_floor"], ",".join(payload["actors"])]
	)


## The print line `submit_panel_resolved` emits, factored out for the same
## reason `play_events_line()` is (#278): a `print()` line's content is
## otherwise not assertable by any stdout-capture facility in this repo.
##
## Let go pays nothing (D-DEATH), so its line carries no `paid_with=` segment
## at all rather than the ceiling default every other option gets.
func panel_resolved_log_line(payload: Dictionary) -> String:
	var line := (
		"panel_resolved: %s %s %s" % [payload["actor"], payload["option"], payload["outcome"]]
	)
	if payload["option"] == DownedResolver.LET_GO:
		line += " cost=%s" % payload["cost"]
	else:
		var paid_with: String = str(payload.get("paid_with", ContractLinkChecks.PAID_WITH_DEFAULT))
		line += " paid_with=%s cost=%s" % [paid_with, payload["cost"]]
	if payload.has("skill_id"):
		line += " skill_id=%s" % payload["skill_id"]
	return line


## The print line `submit_death` emits, factored out for the same reason
## `panel_resolved_log_line` is: a `print()` line's content is otherwise not
## assertable by any stdout-capture facility in this repo.
func death_log_line(payload: Dictionary) -> String:
	var line := "death: %s killed by %s" % [payload["actor"], payload["killer"]]
	if payload.has(ContractLinkChecks.KEPT_SKILLS_FIELD):
		line += (
			" %s=%s"
			% [
				ContractLinkChecks.KEPT_SKILLS_FIELD,
				",".join(PackedStringArray(payload[ContractLinkChecks.KEPT_SKILLS_FIELD])),
			]
		)
	return line


func events() -> Array:
	return _events


## One line a capture wrapper can grep: how many Events landed, and how they
## split across verb/outcome pairs. Lives on the sink rather than in either
## driver because the scripted playtest capture and the C6 demo bot both print
## it, and two copies would drift the moment the format changed.
func play_events_line() -> String:
	var verbs: Dictionary = {}
	for event: Dictionary in _events:
		var key: String = "%s/%s" % [str(event.get("verb", "?")), str(event.get("outcome", "?"))]
		verbs[key] = int(verbs.get(key, 0)) + 1
	return "PLAY_EVENTS total=%d verbs=%s" % [_events.size(), verbs]


func clear() -> void:
	_events.clear()
