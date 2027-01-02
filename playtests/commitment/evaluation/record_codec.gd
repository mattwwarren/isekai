class_name RecordCodec
extends RefCounted


## JSON is only the envelope. No engine object or executable Variant decoding.
static func _pack(value: Variant, errors: Array) -> Variant:
	match typeof(value):
		TYPE_STRING_NAME:
			return String(value)
		TYPE_INT:
			return ["i", str(value)]
		TYPE_FLOAT:
			return ["f", PackedFloat64Array([value]).to_byte_array().hex_encode()]
		TYPE_VECTOR2:
			return ["v", _pack(value.x, errors), _pack(value.y, errors)]
		TYPE_VECTOR2I:
			return ["p", _pack(value.x, errors), _pack(value.y, errors)]
		TYPE_ARRAY:
			return ["a", value.map(_pack.bind(errors))]
		TYPE_DICTIONARY:
			var pairs := []
			for key: Variant in value:
				pairs.append([_pack(key, errors), _pack(value[key], errors)])
			pairs.sort_custom(_before)
			return ["d", pairs]
		TYPE_NIL, TYPE_STRING, TYPE_BOOL:
			return value
		_:
			errors.append(typeof(value))
			return null


static func _before(a: Array, b: Array) -> bool:
	if a[0] is String and b[0] is String:
		return a[0] < b[0]
	return JSON.stringify(a[0]) < JSON.stringify(b[0])


static func _unpack(value: Variant) -> Variant:
	if not value is Array:
		return value if typeof(value) in [TYPE_NIL, TYPE_BOOL, TYPE_STRING] else null
	if value.size() == 3 and value[0] in ["p", "v"]:
		var x: Variant = _unpack(value[1])
		var y: Variant = _unpack(value[2])
		if value[0] == "p" and x is int and y is int:
			return Vector2i(x, y)
		if value[0] == "v" and x is float and y is float:
			return Vector2(x, y)
	if value.size() != 2:
		return null
	return _scalar_or_collection(value[0], value[1])


static func _scalar_or_collection(tag: Variant, raw: Variant) -> Variant:
	if raw is String:
		if tag == "i" and raw.is_valid_int():
			return raw.to_int()
		if tag == "f" and raw.length() == 16 and raw.is_valid_hex_number(false):
			return raw.hex_decode().decode_double(0)
	if raw is Array:
		if tag == "a":
			return raw.map(_unpack)
		if tag == "d":
			var result: Dictionary = {}
			for pair: Variant in raw:
				if not pair is Array or pair.size() != 2:
					return null
				var key: Variant = _unpack(pair[0])
				if result.has(key):
					return null
				result[key] = _unpack(pair[1])
			return result
	return null


static func encode(value: Variant) -> String:
	var errors := []
	var packed: Variant = _pack(value, errors)
	return JSON.stringify(packed) if errors.is_empty() else ""


static func digest(value: Variant) -> String:
	return encode(value).sha256_text()


static func decode(source: String) -> Dictionary:
	var json := JSON.new()
	if json.parse(source) != OK:
		return {}
	var value: Variant = _unpack(json.data)
	# Reject coercions, duplicate keys, out-of-range integers and unknown tags.
	return value if value is Dictionary and encode(value) == source else {}


static func session(synthetic: bool) -> String:
	var root := "user://synthetic-evaluation" if synthetic else "user://evaluation"
	var id := Crypto.new().generate_random_bytes(16).hex_encode()
	return root.path_join(id)


static func read(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	return decode(FileAccess.get_file_as_string(path))


static func write(path: String, value: Dictionary, checkpoint := false) -> bool:
	var absolute := ProjectSettings.globalize_path(path)
	if not checkpoint and FileAccess.file_exists(absolute):
		return false
	if FileAccess.file_exists(absolute.get_base_dir()):
		return false
	if DirAccess.make_dir_recursive_absolute(absolute.get_base_dir()) != OK:
		return false
	var encoded := encode(value)
	if encoded.is_empty():
		return false
	var temp := absolute + ".tmp"
	var file := FileAccess.open(temp, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(encoded)
	file.flush()
	var ok := file.get_error() == OK
	file.close()
	if not ok or FileAccess.get_file_as_string(temp) != encoded:
		return false
	return DirAccess.rename_absolute(temp, absolute) == OK
