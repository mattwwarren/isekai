extends Node

## The shipped persona-name pool, read once off `contract/personas/shipped.json`.
##
## Kept separate from `ContractLoader` so the loader's shared-vocabulary API
## remains within its public-method ceiling.

var _names: Array = []
var _loaded := false


func names() -> Array:
	_ensure_loaded()
	return _names.duplicate()


func _ready() -> void:
	_ensure_loaded()


func _ensure_loaded() -> void:
	if _loaded:
		return
	_loaded = true
	var path := "%s/personas/shipped.json" % ContractLoader.contract_dir()
	var parsed: Variant = ContractLoader.read_json(path)
	if typeof(parsed) != TYPE_DICTIONARY or typeof(parsed.get("names")) != TYPE_ARRAY:
		push_error("persona_catalog: cannot read %s" % path)
		return
	_names = parsed["names"]
