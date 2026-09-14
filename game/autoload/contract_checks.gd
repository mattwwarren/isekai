class_name ContractChecks
extends RefCounted

## The per-key checks every ContractLoader validator is built from: shape,
## enum membership, bounded strings, numbers, integers, booleans. Stateless on
## purpose, so they read the same from any validator and from tests. They
## append to `errors` and never raise; the loader owns what a document is,
## these own what a field is.


static func bool_value(doc: Dictionary, key: String, where: String, errors: Array) -> void:
	if not doc.has(key):
		return
	if typeof(doc[key]) != TYPE_BOOL:
		errors.append("%s.%s: expected a boolean" % [where, key])


## Returns true whenever doc is a Dictionary, even if required-key errors were
## just appended — the bool only gates "safe to keep indexing into doc for
## further per-key checks," not "doc is a valid document."
static func shape(
	doc: Variant, required: Array, optional: Array, where: String, errors: Array
) -> bool:
	if typeof(doc) != TYPE_DICTIONARY:
		errors.append("%s: expected an object" % where)
		return false
	for key in required:
		if not doc.has(key):
			errors.append("%s: missing required key %s" % [where, key])
	var allowed: Array = required + optional
	for key in doc.keys():
		if not key in allowed:
			errors.append("%s: unexpected key %s" % [where, str(key)])
	return true


static func enum_value(
	doc: Dictionary, key: String, allowed: Array, where: String, errors: Array
) -> void:
	if not doc.has(key):
		return
	if not doc[key] in allowed:
		errors.append("%s.%s: %s is not a legal value" % [where, key, str(doc[key])])


static func non_empty_string(doc: Dictionary, key: String, where: String, errors: Array) -> void:
	if not doc.has(key):
		return
	var value: Variant = doc[key]
	if typeof(value) != TYPE_STRING or value.is_empty():
		errors.append("%s.%s: expected a non-empty string" % [where, key])


static func bounded_string(
	doc: Dictionary, key: String, max_len: int, where: String, errors: Array
) -> void:
	if not doc.has(key):
		return
	var value: Variant = doc[key]
	if typeof(value) != TYPE_STRING:
		errors.append("%s.%s: expected a string" % [where, key])
		return
	if value.length() > max_len:
		errors.append("%s.%s: longer than %d characters" % [where, key, max_len])


static func string_array(doc: Dictionary, key: String, where: String, errors: Array) -> void:
	if not doc.has(key):
		return
	var value: Variant = doc[key]
	if typeof(value) != TYPE_ARRAY:
		errors.append("%s.%s: expected an array" % [where, key])
		return
	for entry in value:
		if typeof(entry) != TYPE_STRING or entry.is_empty():
			errors.append("%s.%s: expected non-empty strings" % [where, key])
			return


static func number(
	doc: Dictionary, key: String, minimum: float, maximum: float, where: String, errors: Array
) -> void:
	if not doc.has(key):
		return
	var value: Variant = doc[key]
	if not is_number(value):
		errors.append("%s.%s: expected a number" % [where, key])
		return
	if value < minimum or value > maximum:
		errors.append("%s.%s: outside [%s, %s]" % [where, key, str(minimum), str(maximum)])


static func integer(
	doc: Dictionary, key: String, minimum: float, where: String, errors: Array
) -> void:
	if not doc.has(key):
		return
	var value: Variant = doc[key]
	if not is_integer(value):
		errors.append("%s.%s: expected an integer" % [where, key])
		return
	if value < minimum:
		errors.append("%s.%s: below %s" % [where, key, str(minimum)])


static func is_integer(value: Variant) -> bool:
	if typeof(value) == TYPE_INT:
		return true
	if typeof(value) != TYPE_FLOAT:
		return false
	return is_equal_approx(value, floor(value))


static func is_number(value: Variant) -> bool:
	var kind := typeof(value)
	return kind == TYPE_INT or kind == TYPE_FLOAT
