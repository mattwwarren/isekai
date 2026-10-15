class_name ContractDecayChecks
extends RefCounted

## The decay grammar: the debt a death once carried and the player's answer to
## it. Split out of `ContractLoader` the way `ContractBacklashChecks` was — the
## loader owns what a document type is and dispatches to here; this owns what a
## decay document looks like. Stateless, and needs no vocabulary: its bounds are
## read as `ContractLoader` constants, the way `ContractRotationChecks` reads them.


## What a death used to cost, and the skills the debt could be taken from. The
## game no longer receives one (RFC 0007 A2/B3); the validator stays while the
## contract still ships the schema and its fixtures.
static func _validate_decay_debt(doc: Variant, where: String, errors: Array) -> void:
	var required := ["actor", "floor", "pending_decay", "skills"]
	if not ContractChecks.shape(doc, required, [], where, errors):
		return
	ContractChecks.non_empty_string(doc, "actor", where, errors)
	ContractChecks.integer(doc, "floor", 0.0, where, errors)
	ContractChecks.number(doc, "pending_decay", 0.0, ContractLoader.DECAY_DEBT_CAP, where, errors)
	_validate_skill_snapshots(doc, where, errors)


## An actor who dies before earning a skill still owes a debt, so an empty list
## is legal — a missing one is not.
static func _validate_skill_snapshots(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("skills"):
		return
	var skills: Variant = doc["skills"]
	if typeof(skills) != TYPE_ARRAY:
		errors.append("%s.skills: expected an array" % where)
		return
	for index in skills.size():
		var skill_where := "%s.skills[%d]" % [where, index]
		var snapshot: Variant = skills[index]
		if not ContractChecks.shape(
			snapshot, ["skill_id", "name", "proficiency"], [], skill_where, errors
		):
			continue
		ContractChecks.non_empty_string(snapshot, "skill_id", skill_where, errors)
		ContractChecks.non_empty_string(snapshot, "name", skill_where, errors)
		ContractChecks.bounded_string(
			snapshot, "name", ContractLoader.NAME_MAX_LEN, skill_where, errors
		)
		ContractChecks.number(snapshot, "proficiency", 0.0, INF, skill_where, errors)


## The player's answer: where the debt lands, or a request to start the tree
## over. `distribution` and `reset` are both optional, which is why they are
## `ContractChecks.shape`'s optional half rather than its required one.
static func _validate_decay_distribution(doc: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(doc, ["actor"], ["distribution", "reset"], where, errors):
		return
	ContractChecks.non_empty_string(doc, "actor", where, errors)
	ContractChecks.bool_value(doc, "reset", where, errors)
	_validate_distribution_shares(doc, where, errors)
	# The two are alternatives; carrying both hides which one the oracle honoured.
	var shares: Variant = doc.get("distribution", {})
	if (
		doc.get("reset", false) == true
		and typeof(shares) == TYPE_DICTIONARY
		and not shares.is_empty()
	):
		errors.append("%s: reset and distribution are mutually exclusive" % where)


static func _validate_distribution_shares(doc: Dictionary, where: String, errors: Array) -> void:
	if not doc.has("distribution"):
		return
	var shares: Variant = doc["distribution"]
	if typeof(shares) != TYPE_DICTIONARY:
		errors.append("%s.distribution: expected an object" % where)
		return
	for key: Variant in shares.keys():
		if typeof(key) != TYPE_STRING or key.is_empty():
			errors.append("%s.distribution: expected non-empty skill ids" % where)
			continue
		ContractChecks.number(shares, key, 0.0, INF, "%s.distribution" % where, errors)
