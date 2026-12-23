extends GdUnitTestSuite

const PRESETS_PATH := "res://export_presets.cfg"
const RUNTIME_CONTRACT_FILES := [
	"schema/common.json",
	"schema/backlash.json",
	"motifs/shipped.json",
	"origins/shipped.json",
	"personas/shipped.json",
	"marks/shipped.json",
	"fixtures/backlash/valid/01_panel_shuffle.json",
	"fixtures/backlash/valid/02_verb_substitute.json",
	"fixtures/backlash/valid/03_aim_drift.json",
	"fixtures/backlash/valid/04_dark_surge.json",
	"fixtures/backlash/valid/05_max_duration.json",
]
const PACKED_LICENSE_PATHS := [
	"assets/fonts/Inter-OFL.txt",
	"assets/fonts/SourceSerif4-OFL.txt",
	"licenses/godot.txt",
	"addons/gdUnit4/LICENSE",
]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_desktop_presets_target_the_supported_x86_64_platforms() -> void:
	var config := _load_presets()
	assert_str(config.get_value("preset.0", "name", "")).is_equal("Linux")
	assert_str(config.get_value("preset.0", "platform", "")).is_equal("Linux")
	assert_str(config.get_value("preset.0.options", "binary_format/architecture", "")).is_equal(
		"x86_64"
	)
	assert_str(config.get_value("preset.1", "name", "")).is_equal("Windows Desktop")
	assert_str(config.get_value("preset.1", "platform", "")).is_equal("Windows Desktop")
	assert_str(config.get_value("preset.1.options", "binary_format/architecture", "")).is_equal(
		"x86_64"
	)


func test_desktop_presets_embed_the_project_pack() -> void:
	var config := _load_presets()
	for preset in ["preset.0", "preset.1"]:
		(
			assert_bool(
				bool(config.get_value("%s.options" % preset, "binary_format/embed_pck", false))
			)
			. override_failure_message("%s must embed the project pack" % preset)
			. is_true()
		)


func test_all_presets_include_the_runtime_contract_directory() -> void:
	var config := _load_presets()
	for preset in ["preset.0", "preset.1", "preset.2"]:
		var include_filter := String(config.get_value(preset, "include_filter", ""))
		(
			assert_bool(include_filter.split(",").has("contract"))
			. override_failure_message("%s must include the runtime contract directory" % preset)
			. is_true()
		)


func test_all_presets_pack_the_license_texts() -> void:
	var config := _load_presets()
	for preset in ["preset.0", "preset.1", "preset.2"]:
		var filters := String(config.get_value(preset, "include_filter", "")).split(",")
		for path: String in PACKED_LICENSE_PATHS:
			(
				assert_bool(FileAccess.file_exists("res://%s" % path))
				. override_failure_message("license text is missing: %s" % path)
				. is_true()
			)
			# Models Godot's include-filter matching; only an export proves packing.
			var matched := false
			for filter in filters:
				matched = matched or path.matchn(filter)
			(
				assert_bool(matched)
				. override_failure_message("%s does not pack %s" % [preset, path])
				. is_true()
			)


func test_the_godot_license_text_is_the_engines() -> void:
	assert_str(FileAccess.get_file_as_string("res://licenses/godot.txt").strip_edges()).is_equal(
		Engine.get_license_text().strip_edges()
	)


func test_no_preset_or_setting_embeds_a_host_address() -> void:
	for setting in ["isekai/default_connect_host", "isekai/default_connect_host.android"]:
		(
			assert_bool(ProjectSettings.has_setting(setting))
			. override_failure_message("%s is not declared" % setting)
			. is_true()
		)
		assert_str(String(ProjectSettings.get_setting(setting, ""))).is_empty()
	var config := _load_presets()
	assert_bool(config.has_section_key("preset.2.options", "command_line/extra_args")).is_true()
	(
		assert_str(String(config.get_value("preset.2.options", "command_line/extra_args", "")))
		. is_empty()
	)


func test_android_preset_is_a_landscape_arm64_client_with_network_access() -> void:
	var config := _load_presets()
	assert_str(config.get_value("preset.2", "name", "")).is_equal("Android")
	assert_str(config.get_value("preset.2", "platform", "")).is_equal("Android")
	assert_bool(bool(config.get_value("preset.2", "runnable", true))).is_false()
	(
		assert_bool(bool(config.get_value("preset.2.options", "architectures/arm64-v8a", false)))
		. is_true()
	)
	assert_str(config.get_value("preset.2.options", "gradle_build/min_sdk", "")).is_equal("")
	assert_bool(bool(config.get_value("preset.2.options", "permissions/internet", false))).is_true()
	(
		assert_int(int(ProjectSettings.get_setting("display/window/handheld/orientation", -1)))
		. is_equal(DisplayServer.SCREEN_LANDSCAPE)
	)


func test_android_uses_the_mobile_renderer_and_texture_compression() -> void:
	(
		assert_str(ProjectSettings.get_setting("rendering/renderer/rendering_method.mobile", ""))
		. is_equal("mobile")
	)
	(
		assert_bool(
			bool(
				ProjectSettings.get_setting(
					"rendering/textures/vram_compression/import_etc2_astc", false
				)
			)
		)
		. is_true()
	)


func test_exports_bundle_the_runtime_contract_payload() -> void:
	var canonical_dir := ContractLoader.contract_dir()
	for relative_path in RUNTIME_CONTRACT_FILES:
		var canonical_file := FileAccess.open(
			"%s/%s" % [canonical_dir, relative_path], FileAccess.READ
		)
		var bundled_file := FileAccess.open("res://contract/%s" % relative_path, FileAccess.READ)
		(
			assert_bool(canonical_file != null)
			. override_failure_message("canonical contract file is missing: %s" % relative_path)
			. is_true()
		)
		(
			assert_bool(bundled_file != null)
			. override_failure_message("bundled contract file is missing: %s" % relative_path)
			. is_true()
		)
		if canonical_file == null or bundled_file == null:
			continue
		(
			assert_str(bundled_file.get_as_text())
			. override_failure_message("bundled contract file is stale: %s" % relative_path)
			. is_equal(canonical_file.get_as_text())
		)


func _load_presets() -> ConfigFile:
	var config := ConfigFile.new()
	assert_int(config.load(PRESETS_PATH)).is_equal(OK)
	return config
