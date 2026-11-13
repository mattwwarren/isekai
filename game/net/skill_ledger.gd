extends Node

## What the oracle has granted, held on every peer (RFC 0001 C1).
##
## Grants are idempotent per actor and skill id, and that is a requirement rather
## than a nicety: the oracle resends every grant no ack has covered on each hello,
## while two players may legitimately hold the same shipped starting rite.
##
## Every grant is validated against the same contract the oracle validated it
## against on the way out, for the reason `EventSink.submit` validates on the
## way in — drift has to be loud where it happens, not at the CI matrix diff.
##
## The synchronizer is built in code rather than in a scene: an autoload has no
## `.tscn` of its own, and the replicated list is one property.

## R6: fires once a new grant is actually added — never on a duplicate/rejected one.
signal skill_granted(actor_id: String, skill: Dictionary)
signal skill_changed(actor_id: String, skill: Dictionary)

const SYNCHRONIZER_NAME := "SkillSynchronizer"

var skills: Array = []


func _ready() -> void:
	_install_synchronizer()


## Returns whether this call is the one that added the skill. False covers both
## refusals — off-contract and already-known — because neither leaves the caller
## anything to do.
## `retires` (RFC 0015 B6, fuse): ids the actor's ledger drops in the same
## reassignment that adds the child. Only ids this actor holds are removed, the
## grant never retires itself, and a resend of an already-held child still
## retires its parents (it heals a lost retire). Returns whether this call added
## the child.
func apply_grant(actor: String, skill: Dictionary, retires: Array = []) -> bool:
	var errors: Array = ContractLoader.validate("skill", skill)
	if not errors.is_empty():
		push_error("grant: %s rejected: %s" % [str(skill.get("id", "?")), str(errors)])
		return false
	var skill_id := str(skill["id"])
	var removed := PackedStringArray()
	for retired: Variant in retires:
		var retired_id := str(retired)
		if retired_id != skill_id and has_skill_for(actor, retired_id):
			removed.append(retired_id)
	# Named in `retires` order, which is the elder parent first (contract README
	# "Two parents in `lineage`"), not in ledger order.
	var removed_names: Array = []
	for removed_id: String in removed:
		for held: Dictionary in skills:
			if String(held.get("actor", "")) == actor and String(held.get("id", "")) == removed_id:
				removed_names.append(str(held.get("name", removed_id)))
				break
	var added := not has_skill_for(actor, skill_id)
	if not added and removed.is_empty():
		return false
	# The whole validated document, not just {actor, id, name}: `EffectInterpreter`
	# folds `effects` at resolution time and reads `trigger`, `costs` and
	# `proficiency` to do it, so a ledger that kept only the label would leave it
	# nothing to work from — and a second store beside this one would be a second
	# answer to "what is a skill". Duplicated so a caller that mutates the dict it
	# handed in cannot reach back into what replicates.
	var kept: Array = []
	for held: Dictionary in skills:
		if not (String(held.get("actor", "")) == actor and removed.has(String(held.get("id", "")))):
			kept.append(held)
	if added:
		var entry: Dictionary = skill.duplicate(true)
		entry["actor"] = actor
		kept.append(entry)
	# Reassigned rather than appended: a MultiplayerSynchronizer watching a
	# property only notices a new value, never a mutation of the old one. The
	# parents leave in this same reassignment as the child arrives.
	skills = kept
	if not removed.is_empty():
		print(retire_log_line(removed_names, str(skill["name"])))
	if not added:
		return false
	print("grant: %s learned %s (%s)" % [actor, str(skill["name"]), skill_id])
	skill_granted.emit(actor, skill)
	return true


## The print line a fuse emits when a grant retires its parents, factored out
## for `trim_log_line`'s reason. Display names, as the `grant:` line uses.
static func retire_log_line(removed_names: Array, child_name: String) -> String:
	if removed_names.size() == 1:
		return "retire: %s retired by fuse into %s" % [str(removed_names[0]), child_name]
	return (
		"retire: %s and %s retired by fuse into %s"
		% [str(removed_names[0]), str(removed_names[1]), child_name]
	)


func has_skill(skill_id: String) -> bool:
	for entry in skills:
		if entry["id"] == skill_id:
			return true
	return false


## Two players may take the same shipped starting rite. The document id is
## globally unique for oracle replay, but the actor owner is part of the actual
## ledger entry, so duplicate ids on different bodies must not reject a valid
## per-player starting choice.
func has_skill_for(actor: String, skill_id: String) -> bool:
	for entry in skills:
		if String(entry.get("actor", "")) == actor and String(entry.get("id", "")) == skill_id:
			return true
	return false


func skills_for(actor: String) -> Array:
	var out: Array = []
	for entry in skills:
		if entry["actor"] == actor:
			out.append(entry)
	return out


func sacrifice_skill(actor: String, skill_id: String, amount: float) -> bool:
	"""Offline rebirth's small analogue of oracle-owned selective decay."""
	if amount <= 0.0:
		return false
	for index in skills.size():
		var entry: Dictionary = skills[index]
		if String(entry.get("actor", "")) != actor or String(entry.get("id", "")) != skill_id:
			continue
		var updated := entry.duplicate(true)
		updated["proficiency"] = maxf(0.0, float(updated.get("proficiency", 0.0)) - amount)
		skills[index] = updated
		# Reassign so the synchronizer sees the change, matching apply_grant's
		# append-by-replacement convention.
		skills = skills.duplicate(true)
		skill_changed.emit(actor, updated)
		return true
	return false


## The oracle's absolute proficiency for `actor`'s skills (#784, D-SPLIT), applied
## update-only: each entry whose id `actor` holds sets that skill's proficiency;
## a held skill whose id is absent keeps its value; an id `actor` does not hold
## is ignored with a warning and never added. Compared exactly (`!=`), never
## within a tolerance: a pushed figure is the oracle's exact double, so a re-send
## compares equal, while `is_equal_approx` near zero would swallow the ~1e-6 a
## drained skill's first fire lands at and leave the body unable to pay with a
## skill the oracle holds payable (D-SACRIFICE). Reassigns the array once, for
## `apply_grant`'s reason, then emits `skill_changed` per changed entry. Returns
## how many entries changed.
func apply_proficiencies(actor: String, entries: Array) -> int:
	var pushed: Dictionary = {}
	for entry: Dictionary in entries:
		var skill_id := str(entry["id"])
		if not has_skill_for(actor, skill_id):
			push_warning(unheld_proficiency_line(actor, skill_id))
			continue
		pushed[skill_id] = float(entry["proficiency"])
	var updated_entries: Array = []
	var changed: Array = []
	for entry: Dictionary in skills:
		var skill_id := String(entry.get("id", ""))
		if (
			String(entry.get("actor", "")) == actor
			and pushed.has(skill_id)
			and float(pushed[skill_id]) != float(entry.get("proficiency", 0.0))
		):
			var updated := entry.duplicate(true)
			updated["proficiency"] = float(pushed[skill_id])
			updated_entries.append(updated)
			changed.append(updated)
		else:
			updated_entries.append(entry)
	if changed.is_empty():
		return 0
	skills = updated_entries
	for updated: Dictionary in changed:
		skill_changed.emit(actor, updated)
	return changed.size()


## The warning an id `actor` does not hold draws, factored out for
## `trim_log_line`'s reason: a `push_warning` line is otherwise not assertable.
static func unheld_proficiency_line(actor: String, skill_id: String) -> String:
	return "skills: %s holds no %s; proficiency ignored" % [actor, skill_id]


## A death keeps the skills it named and loses the rest (D-DEATH, RFC 0007 B3,
## RFC 0011): every entry `actor` holds whose id is not in
## `keep_skill_ids` is dropped, each kept one at the proficiency it had, in the
## ledger's own order rather than the order named. An empty list keeps nothing; a
## name the body does not hold keeps nothing extra. Other actors' entries are
## untouched. The oracle's late answer to a bought slot it refused is
## `trim_keep`'s, not this one's.
func keep_only(actor: String, keep_skill_ids: PackedStringArray) -> void:
	var kept: Array = []
	for entry: Dictionary in skills:
		if (
			String(entry.get("actor", "")) != actor
			or keep_skill_ids.has(String(entry.get("id", "")))
		):
			kept.append(entry)
	if kept.size() == skills.size():
		return
	# Reassigned rather than filtered in place, for `apply_grant`'s reason: the
	# synchronizer only notices a new value.
	skills = kept


## The oracle's answer to a death that bought a slot (#567, RFC 0011
## A2): it keeps the first `held` ids named and the game forgets the rest. The
## oracle's kept set is the right one (D-PREDICT, D-SPLIT), so every id `named`
## at index `held` or later that `actor` holds is dropped and returned in the
## order named; everything else, unnamed ids included, stays at the proficiency
## it had. A body may have been reborn holding new grants by the time the answer
## lands, which is why this is not `keep_only`. `held` below one counts as one:
## the first name is never forgotten. Like `keep_only` it emits no signal.
##
## This mirrors the oracle's refusal rule rather than reading a kept set off the
## wire: `decide_keep`'s fallback `named[:slots]` (`skill_keep.py`) and the
## contract's `death` description. A change to that rule, or a new way to buy a
## slot, changes this function with it and with the golden death-to-refresh
## fixture pair that pins the two together (#587).
func trim_keep(actor: String, named: PackedStringArray, held: int) -> PackedStringArray:
	var removed := PackedStringArray()
	for index: int in range(maxi(held, 1), named.size()):
		if has_skill_for(actor, named[index]):
			removed.append(named[index])
	if removed.is_empty():
		return removed
	var kept: Array = []
	for entry: Dictionary in skills:
		if String(entry.get("actor", "")) != actor or not removed.has(String(entry.get("id", ""))):
			kept.append(entry)
	# Reassigned rather than filtered in place, for `apply_grant`'s reason: the
	# synchronizer only notices a new value.
	skills = kept
	print(trim_log_line(actor, removed, held))
	return removed


## The print line a trim emits, factored out for the reason
## `OracleLink.hello_log_line` is: a `print()` line's content is otherwise not
## assertable.
static func trim_log_line(actor: String, removed: PackedStringArray, held: int) -> String:
	return "ledger: %s forgot %s (oracle holds %d)" % [actor, ",".join(removed), held]


## Also empties the mined-motif registry (`MotifCatalog.clear_mined`), which the
## grants it holds were registered into. No production caller: it isolates
## suites, and the `--reverse` run guards a registered id leaking into the next.
## If production ever calls it, the oracle does not resend an acked grant, so a
## document cleared here would not come back.
func clear() -> void:
	skills = []
	MotifCatalog.clear_mined()


func _install_synchronizer() -> void:
	var property := NodePath(".:skills")
	var config := SceneReplicationConfig.new()
	config.add_property(property)
	config.property_set_spawn(property, true)
	# Grants and proficiency changes reassign the Array, so on-change delivery
	# sends the ledger only when one of those changes happens. Reconnects still
	# receive the current value because spawn replication remains enabled above.
	config.property_set_replication_mode(
		property, SceneReplicationConfig.REPLICATION_MODE_ON_CHANGE
	)
	var synchronizer := MultiplayerSynchronizer.new()
	synchronizer.name = SYNCHRONIZER_NAME
	synchronizer.root_path = NodePath("..")
	synchronizer.replication_config = config
	add_child(synchronizer)
