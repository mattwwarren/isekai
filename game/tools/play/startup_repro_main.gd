extends Node

## Boots the reproduction driver under the tree root, then hands control to the
## real game scene. Keeping the driver above the scene change means its frame
## counter and held input survive while `main.tscn` creates the Arena.


func _ready() -> void:
	var driver := Node.new()
	driver.name = "StartupReproDriver"
	driver.set_script(load("res://tools/play/startup_repro_driver.gd"))
	get_tree().root.add_child.call_deferred(driver)
	get_tree().change_scene_to_file.call_deferred("res://main.tscn")
