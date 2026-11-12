class_name ShortPool
extends RefCounted

## The pool a red roll is priced against and rolled against (D-RED, RFC 0015 B3).
## A verb short in body rolls against body; a verb whose body cost is payable but
## whose infusion mana is not rolls against mana (`VerbPayment.Route.RED_MANA`).
## The formula is the same for either pool, `RedRoll.deficit_pct`, so this is only
## a value and the factory that picks the pool. It is the game twin of the
## oracle's `fight._short_pool`.

var pool_name := ""
var current := 0.0
var maximum := 0.0


func _init(p_pool_name: String, p_current: float, p_maximum: float) -> void:
	pool_name = p_pool_name
	current = p_current
	maximum = p_maximum


## How deep in the red this pool already sits, as a percentage of one full pool.
func deficit_pct() -> float:
	return RedRoll.deficit_pct(current, maximum)


## The pool `effective` is short in. Mana only for the infused-mana-short route;
## every other route, including a plain verb short in body, rolls against body.
static func of(actor: Actor, effective: VerbSpec) -> ShortPool:
	if VerbPayment.route(actor, effective) == VerbPayment.Route.RED_MANA:
		var mana := actor.mana_component
		return ShortPool.new(ManaComponent.POOL, mana.current, mana.mana_params.max_mana)
	var body := actor.body_component
	return ShortPool.new(BodyComponent.POOL, body.current, body.body_params.max_body)
