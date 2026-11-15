extends SceneTree

## Writes the game's half of the CI fixture drift check.
##
## Keys match the oracle's matrix exactly; the verdict field is named "valid"
## where the oracle names it "schema_valid" so the diff script cannot compare a
## matrix to itself.

const DOC_TYPES := [
	"event",
	"motif",
	"effect",
	"skill",
	"backlash",
	"floor",
	"rumor",
	"decay_debt",
	"decay_distribution",
	"link_message",
	"rotation",
	"marks",
]
const KINDS := ["valid", "invalid"]
const REPORT_DIR := "res://reports"
const REPORT_PATH := "res://reports/contract-results.json"


func _initialize() -> void:
	# A `-s` script is compiled before autoloads enter the global scope, so the
	# singleton has to be reached by node path rather than by name.
	var loader: Node = get_root().get_node_or_null("ContractLoader")
	if loader == null:
		push_error("contract: the ContractLoader autoload is not registered")
		quit(1)
		return

	var contract_dir: String = loader.contract_dir()
	var matrix := {}
	for doc_type in DOC_TYPES:
		for kind in KINDS:
			var dir_path := "%s/fixtures/%s/%s" % [contract_dir, doc_type, kind]
			var dir := DirAccess.open(dir_path)
			if dir == null:
				push_error("contract: no fixture directory at %s" % dir_path)
				quit(1)
				return
			for file_name in dir.get_files():
				if not file_name.ends_with(".json"):
					continue
				var doc: Variant = _read_doc("%s/%s" % [dir_path, file_name])
				var key := "%s/%s/%s" % [doc_type, kind, file_name]
				var errors: Array = loader.validate(doc_type, doc)
				matrix[key] = {"valid": errors.is_empty()}

	if matrix.is_empty():
		push_error("contract: no fixtures were judged")
		quit(1)
		return

	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(REPORT_DIR))
	var out := FileAccess.open(REPORT_PATH, FileAccess.WRITE)
	if out == null:
		push_error("contract: cannot write %s" % REPORT_PATH)
		quit(1)
		return
	out.store_string(JSON.stringify(matrix, "  ", true) + "\n")
	out.close()
	print("contract: judged %d fixtures -> %s" % [matrix.size(), REPORT_PATH])
	quit(0)


func _read_doc(path: String) -> Variant:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_error("contract: cannot read %s" % path)
		return {}
	return JSON.parse_string(file.get_as_text())
