extends GdUnitTestSuite

const MAIN_SCENE_PATH := "res://main.tscn"


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_main_scene_root_is_named_main() -> void:
	var scene: PackedScene = load(MAIN_SCENE_PATH)
	assert_object(scene).is_not_null()
	var root: Node = auto_free(scene.instantiate())
	assert_str(String(root.name)).is_equal("Main")
