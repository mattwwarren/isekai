extends Node

## Boots the reproduction driver under the tree root, then hands control to the
## real game scene. Keeping the driver above the scene change means its frame
## counter and held input survive while `main.tscn` creates the Arena.


## The observer asserts that nothing moves the body on its own. An opening
## modal would freeze it for a different reason and hide what is under test.
func _ready() -> void:
	GameBootstrap.suppress_intro = true
	var driver := Node.new()
	driver.name = "StartupReproDriver"
	driver.set_script(load("res://tools/play/startup_repro_driver.gd"))
	get_tree().root.add_child.call_deferred(driver)
	get_tree().change_scene_to_file.call_deferred("res://main.tscn")
