class_name SkillOfferCards
extends RefCounted

## The wording of a skill offer (RFC 0017 S1, B1 #1066): the screen's header and
## status line, and the card of an `upgrade` candidate, which reads as an evolution
## or a fusion that names the held skills it replaces. A candidate with no `upgrade`
## is left to `LevelUpScreen`'s own card. Stateless and static, like `LevelUpEntries`;
## the strings are verbatim constants the suite pins.
##
## The status carries no skill XP figure: skill XP is the authority's and does not
## replicate to peers, while this screen also renders on remote ones.

const HEADER := "Skill offer"
const LABEL_EVOLVE := "Evolve"
const LABEL_FUSE := "Fuse"
const LABEL_REPLACES := "Replaces"


static func status_line(waiting: int) -> String:
	return "%s   •   %d waiting" % [HEADER, waiting]


## Whether `choice` is an offer candidate that carries an `upgrade`.
static func is_upgrade(choice: Dictionary) -> bool:
	return choice.get(ContractOfferChecks.UPGRADE_FIELD, null) is Dictionary


## The display name of each parent id, in order: the held skill's name, or the id
## itself when `held` (`SkillLedger.skills_for`) has no entry for it.
static func parent_names(parents: Array, held: Array) -> Array:
	var names: Array = []
	for parent_id: String in parents:
		var shown := parent_id
		for entry: Dictionary in held:
			if String(entry.get("id", "")) == parent_id:
				shown = String(entry.get("name", parent_id))
		names.append(shown)
	return names


## The card of an upgrade candidate: `Evolve <Parent> into <Name>` or `Fuse <A> + <B>
## into <Name>`, the effects line when there is one, then `Replaces <names>`. `names`
## is `parent_names`'s answer, in the upgrade's parent order (a fuse's is elder then
## younger). Empty for a candidate with no `upgrade`.
static func card_text(
	choice: Dictionary, names: Array, effects_line: String, cost_text := ""
) -> String:
	if not is_upgrade(choice):
		return ""
	var upgrade: Dictionary = choice[ContractOfferChecks.UPGRADE_FIELD]
	var child := String(choice.get("name", choice.get("id", "")))
	var joined := ", ".join(names)
	var head := ""
	if upgrade[ContractOfferChecks.UPGRADE_KIND_FIELD] == ContractOfferChecks.UPGRADE_KIND_FUSE:
		head = "%s %s into %s" % [LABEL_FUSE, " + ".join(names), child]
	else:
		head = "%s %s into %s" % [LABEL_EVOLVE, joined, child]
	# The cost rides the head line, after the mana separator, so it reads before the effects.
	if not cost_text.is_empty():
		head += EffectsSummary.MANA_SEPARATOR + cost_text
	var lines: Array[String] = [head]
	if not effects_line.is_empty():
		lines.append(effects_line)
	lines.append("%s %s" % [LABEL_REPLACES, joined])
	return "\n".join(lines)
