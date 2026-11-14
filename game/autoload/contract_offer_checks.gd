class_name ContractOfferChecks
extends RefCounted

## The level-up offer's candidates and entries. Split out of `ContractLinkChecks`
## the way that file was split out of `ContractLoader`, when the link checks
## reached the 1000-line ceiling: the link checks own what a frame is and call
## here for an offer's candidates, its `evolve` and `fuse` entries and a fuse
## pair. Stateless; the link's own constants are read back as
## `ContractLinkChecks` ones, the way `ContractDecayChecks` reads the loader's.

## An offer candidate's optional `upgrade` (RFC 0017 S1, proposal D-OFFERGEN, not
## yet in ARCHITECTURE.md): an evolution of one held skill or a fusion of two. A
## test pins `UPGRADE_KINDS` to the schema's enum, in its order.
const UPGRADE_FIELD := "upgrade"
const UPGRADE_KIND_FIELD := "kind"
const UPGRADE_PARENTS_FIELD := "parents"
const UPGRADE_KIND_EVOLVE := "evolve"
const UPGRADE_KIND_FUSE := "fuse"
const UPGRADE_KINDS := [UPGRADE_KIND_EVOLVE, UPGRADE_KIND_FUSE]


## One offer candidate: a Skill that may also carry `upgrade`. The upgrade is
## checked on its own, then the rest of the candidate gets the full skill check
## with `upgrade` set aside on a copy, so the frame itself is never edited.
static func validate_candidate(
	candidate: Variant, where: String, errors: Array, validate_skill: Callable
) -> void:
	if typeof(candidate) != TYPE_DICTIONARY or not candidate.has(UPGRADE_FIELD):
		validate_skill.call(candidate, where, errors)
		return
	validate_upgrade(candidate[UPGRADE_FIELD], "%s.%s" % [where, UPGRADE_FIELD], errors)
	var skill: Dictionary = candidate.duplicate()
	skill.erase(UPGRADE_FIELD)
	validate_skill.call(skill, where, errors)


## `{kind, parents}`, both required, never null: one parent for an `evolve`, an
## `[elder, younger]` pair for a `fuse`. Whether the parents are the candidate's
## lineage tail, or held, is the oracle's to say at pick time, not the wire's.
static func validate_upgrade(value: Variant, where: String, errors: Array) -> void:
	if not ContractChecks.shape(
		value, [UPGRADE_KIND_FIELD, UPGRADE_PARENTS_FIELD], [], where, errors
	):
		return
	if not value.has(UPGRADE_KIND_FIELD):
		return
	# A null kind is "expected a string", never however GDScript stringifies null.
	if typeof(value[UPGRADE_KIND_FIELD]) != TYPE_STRING:
		errors.append("%s.%s: expected a string" % [where, UPGRADE_KIND_FIELD])
		return
	ContractChecks.enum_value(value, UPGRADE_KIND_FIELD, UPGRADE_KINDS, where, errors)
	if not value[UPGRADE_KIND_FIELD] in UPGRADE_KINDS or not value.has(UPGRADE_PARENTS_FIELD):
		return
	var parents_where := "%s.%s" % [where, UPGRADE_PARENTS_FIELD]
	var parents: Variant = value[UPGRADE_PARENTS_FIELD]
	if typeof(parents) != TYPE_ARRAY:
		errors.append("%s: expected an array" % parents_where)
		return
	if value[UPGRADE_KIND_FIELD] == UPGRADE_KIND_FUSE:
		validate_fuse_pair(parents, parents_where, errors)
		return
	if parents.size() != 1:
		errors.append("%s: expected exactly one skill id" % parents_where)
		return
	ContractLinkChecks.unique_non_empty_strings(
		parents, ContractLinkChecks.OFFER_ENTRY_DUPLICATE, parents_where, errors
	)


## An offer's `evolve`: one to `MAX_OFFER_CANDIDATES` held skill ids, none repeated.
## Deprecated by RFC 0017 D-OFFERGEN and still accepted.
static func validate_evolve(payload: Dictionary, where: String, errors: Array) -> void:
	if not payload.has(ContractLinkChecks.OFFER_EVOLVE_FIELD):
		return
	var evolve_where := "%s.%s" % [where, ContractLinkChecks.OFFER_EVOLVE_FIELD]
	var evolve: Variant = payload[ContractLinkChecks.OFFER_EVOLVE_FIELD]
	if typeof(evolve) != TYPE_ARRAY:
		errors.append("%s: expected an array" % evolve_where)
		return
	var cap := ContractLinkChecks.MAX_OFFER_CANDIDATES
	if evolve.is_empty() or evolve.size() > cap:
		errors.append("%s: between 1 and %d skills" % [evolve_where, cap])
	ContractLinkChecks.unique_non_empty_strings(
		evolve, ContractLinkChecks.OFFER_ENTRY_DUPLICATE, evolve_where, errors
	)


## An offer's `fuse`: one to `MAX_OFFER_CANDIDATES` pairs, none repeated. The same
## pair in reverse order is not a repeat, because a pair is ordered elder first.
## Deprecated by RFC 0017 D-OFFERGEN and still accepted.
static func validate_fuse(payload: Dictionary, where: String, errors: Array) -> void:
	if not payload.has(ContractLinkChecks.OFFER_FUSE_FIELD):
		return
	var fuse_where := "%s.%s" % [where, ContractLinkChecks.OFFER_FUSE_FIELD]
	var fuse: Variant = payload[ContractLinkChecks.OFFER_FUSE_FIELD]
	if typeof(fuse) != TYPE_ARRAY:
		errors.append("%s: expected an array" % fuse_where)
		return
	var cap := ContractLinkChecks.MAX_OFFER_CANDIDATES
	if fuse.is_empty() or fuse.size() > cap:
		errors.append("%s: between 1 and %d pairs" % [fuse_where, cap])
	var seen: Array = []
	for index in fuse.size():
		validate_fuse_pair(fuse[index], "%s[%d]" % [fuse_where, index], errors)
		if seen.has(fuse[index]):
			errors.append("%s: %s" % [fuse_where, ContractLinkChecks.OFFER_ENTRY_DUPLICATE])
			return
		seen.append(fuse[index])


## One fuse pair, an offer's entry, a pick's `fuse_ids` or a fuse upgrade's
## `parents`: exactly two distinct non-empty skill ids, elder first (RFC 0015 S4).
static func validate_fuse_pair(pair: Variant, where: String, errors: Array) -> void:
	if typeof(pair) != TYPE_ARRAY:
		errors.append("%s: expected an array" % where)
		return
	if pair.size() != 2:
		errors.append("%s: expected exactly two skill ids" % where)
	for entry in pair:
		if typeof(entry) != TYPE_STRING or entry.is_empty():
			errors.append("%s: expected non-empty strings" % where)
			return
	if pair.size() == 2 and pair[0] == pair[1]:
		errors.append("%s: %s" % [where, ContractLinkChecks.FUSE_PAIR_REPEATS_SKILL])
