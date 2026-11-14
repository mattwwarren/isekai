class_name SkillNotices
extends Node

## The local player's proficiency-step and evolution notices (#782 R1): a
## floating line over the body when one of its skills climbs into a new 25-point
## step, or when the oracle grants a child of a skill it holds. The texts are
## `SkillReadout`'s; this node only decides when to float them.
##
## Polls and diffs rather than listening: `SkillLedger.skill_changed` and
## `skill_granted` fire only on the peer that applied the change, while the
## `skills` array replicates, and `test_downed_proficiency_recheck.gd` forbids a
## production `skill_changed` subscriber. A change always reassigns the array, so
## a reference check (`is_same`) is the per-frame cost while nothing changes.
##
## Attached by `PlayerLocalSurfaces` to the local player only, so the notices are
## this body's own and never ride a replicated copy.
##
## A reconnect resends every unacknowledged grant, and the network can split a
## parent and its kept child across frames, which would read as an evolution,
## and the first refresh after it as a large jump. So nothing is announced for a
## skill (or, for an evolution, a parent) held for less than `SETTLE_MS`, the
## first scan after attach baselines silently, and the snapshot always advances,
## so a dropped notice is never replayed. Wall-clock, as presentation (D-WALL).

## How long an id must have been held before a change to it is announced.
const SETTLE_MS := 3000

var owner_actor: PlayerActor = null

## The `SkillLedger.skills` array as of the last scan, compared by reference.
var _seen: Array = []
## This body's skill dictionaries as of the last scan.
var _snapshot: Array = []
## Skill id to the msec it was first seen held.
var _first_seen_ms: Dictionary = {}
var _baselined := false
## Skill id to the msec it arrived held, for arrivals since the baseline that
## have not yet been judged against the armed list (RFC 0016 B2).
var _watch: Dictionary = {}


func _process(_delta: float) -> void:
	if owner_actor == null:
		return
	if _baselined and _watch.is_empty() and is_same(SkillLedger.skills, _seen):
		return
	scan(Time.get_ticks_msec())  # wall-clock: presentation


## Diffs this body's ledger entries against the last scan's and floats what the
## change earns. `now_ms` is the presentation clock, injected so a test can
## step it.
func scan(now_ms: int) -> void:
	_seen = SkillLedger.skills
	if owner_actor == null:
		return
	var current := SkillLedger.skills_for(owner_actor.actor_id)
	if not _baselined:
		_baselined = true
		_advance(current, now_ms)
		return
	var settled: Dictionary = {}
	for skill_id: String in _first_seen_ms:
		if now_ms - int(_first_seen_ms[skill_id]) >= SETTLE_MS:
			settled[skill_id] = true
	for skill: Dictionary in current:
		var skill_id := str(skill["id"])
		if not _first_seen_ms.has(skill_id):
			_watch[skill_id] = now_ms
	var lines := SkillReadout.notices_between(_snapshot, current, settled)
	_advance(current, now_ms)
	lines.append_array(_check_unarmed(now_ms))
	_float(lines)


## Judges each watched arrival once it has held `SETTLE_MS`: floats "held
## unarmed" when the body has a hand and the skill is not in it. One that left
## the ledger, or is armed by then, is dropped silently. A body with no hand is
## never unarmed (`ArmedHand.armed_ids_for` is null).
func _check_unarmed(now_ms: int) -> Array[String]:
	var lines: Array[String] = []
	for skill_id: String in _watch.keys():
		if not _first_seen_ms.has(skill_id):
			_watch.erase(skill_id)
			continue
		if now_ms - int(_watch[skill_id]) < SETTLE_MS:
			continue
		_watch.erase(skill_id)
		if SkillReadout.held_unarmed(ArmedHand.armed_ids_for(owner_actor), skill_id):
			var skill := SkillReadout.find_skill(
				SkillLedger.skills_for(owner_actor.actor_id), skill_id
			)
			lines.append(SkillReadout.UNARMED_NOTICE % str(skill["name"]))
	return lines


## Moves the snapshot to `current`: an id held for the first time is stamped
## `now_ms`, and an id no longer held is forgotten, so a regrant starts over.
func _advance(current: Array, now_ms: int) -> void:
	var held: Dictionary = {}
	for skill: Dictionary in current:
		var skill_id := str(skill["id"])
		held[skill_id] = true
		if not _first_seen_ms.has(skill_id):
			_first_seen_ms[skill_id] = now_ms
	for skill_id: String in _first_seen_ms.keys():
		if not held.has(skill_id):
			_first_seen_ms.erase(skill_id)
	_snapshot = current


func _float(lines: Array[String]) -> void:
	if lines.is_empty() or HitStop.is_headless_server():
		return
	var params := owner_actor.feedback_params
	for row: int in lines.size():
		DamageNumbers.request_text(
			owner_actor,
			lines[row],
			params.skill_notice_text_color,
			params.skill_notice_text_fade_ms,
			row
		)
