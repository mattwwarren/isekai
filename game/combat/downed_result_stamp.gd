class_name DownedResultStamp
extends RefCounted

## Stamps the authority's result of one downed-panel action onto the body's
## `DownedResultComponent` (RFC 0015 D3, #988). Called from
## `TurnBasedCombat.request_downed_action` right after the attempt counter
## advances and before the skill sacrifice, so the skill is still in the ledger
## to name. The skill's display name is resolved here, on the authority only, and
## only for a skill payer. A missing component is a no-op.


static func stamp(
	player: PlayerActor,
	option: String,
	result: Dictionary,
	paid_with: String,
	skill_id: String,
	ember_paid: bool
) -> void:
	var component := DownedResultComponent.of(player)
	if component == null:
		return
	var skill_name := ""
	if paid_with == ContractLinkChecks.PAID_WITH_SKILL:
		skill_name = DownedKeepRow.name_for(SkillLedger.skills_for(player.actor_id), skill_id)
	component.downed_result = DownedResult.make(
		player._downed_panel_attempts, option, result, paid_with, skill_name, ember_paid
	)
