class_name DefeatRefund
extends RefCounted

## The defeat refund (proposal D-DEFEATPAY, RFC 0015 B2): a defeat pays the
## victor back a share of each pool, read from the floor document's
## `pool_on_defeat` object. Absent means no refund. Stateless and static, like
## `LevelUpPickHolds`, so the logic stays out of the near-cap `RunState`.
## Called once per defeat from `RunState._record_hostile_defeat`, after the
## `record_defeat` ledger has let the defeat through, so kill and social
## neutralisation share one payment and a replicated death cannot pay twice.

## Private mirrors of `ContractFloorChecks.POOL_ON_DEFEAT_KEYS`, pinned to it by
## the test suite so a rename on either side fails loudly.
const BODY_KEY := "body"
const MANA_KEY := "mana"


## Refunds the victor's pools by the floor's shares. Only a player benefits; an
## enemy or hazard victor is skipped, mirroring `_heal_victor`.
static func pay(victor: Actor, floor_doc: Dictionary) -> void:
	if not victor is PlayerActor:
		return
	var player := victor as PlayerActor
	var shares: Variant = floor_doc.get(ContractFloorChecks.POOL_ON_DEFEAT_FIELD)
	if not shares is Dictionary:
		return
	player.body_component.refund(
		player.body_component.body_params.max_body * _share(shares, BODY_KEY)
	)
	player.mana_component.refund(
		player.mana_component.mana_params.max_mana * _share(shares, MANA_KEY)
	)
	print(
		(
			"progress: defeat refund victor=%s body=%.1f mana=%.1f"
			% [player.actor_id, player.body_component.current, player.mana_component.current]
		)
	)


## A missing key is a zero share; a stray value is clamped to 0..1 rather than
## trusted, so a malformed object cannot pay more than a full pool.
static func _share(shares: Dictionary, key: String) -> float:
	return clampf(float(shares.get(key, 0.0)), 0.0, 1.0)
