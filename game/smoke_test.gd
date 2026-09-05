extends SceneTree

const MAIN_SCENE_PATH := "res://main.tscn"
const EXPECTED_ROOT_NAME := "Main"


func _initialize() -> void:
	var scene: PackedScene = load(MAIN_SCENE_PATH)
	if scene == null:
		push_error("smoke: failed to load %s" % MAIN_SCENE_PATH)
		quit(1)
		return
	var root: Node = scene.instantiate()
	var root_name := String(root.name)
	root.free()
	if root_name != EXPECTED_ROOT_NAME:
		push_error("smoke: root node is %s, expected %s" % [root_name, EXPECTED_ROOT_NAME])
		quit(1)
		return
	print("smoke: ok")
	quit(0)
