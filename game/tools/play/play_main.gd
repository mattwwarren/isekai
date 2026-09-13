extends Node

## Entry point for a scripted playtest capture. Boots the driver under the tree
## root — where it survives the scene change — and then hands control to the
## real game, so the capture exercises `main.tscn` rather than a stand-in.
##
## See the capture command in the repo's root `CLAUDE.md`.


## The capture is a mechanics recording: the opening cards and the First Loan
## would hold the driver at a decision it has no way to answer.
func _ready() -> void:
	GameBootstrap.suppress_intro = true
	var driver := Node.new()
	driver.name = "PlayDriver"
	driver.set_script(load("res://tools/play/play_driver.gd"))
	get_tree().root.add_child.call_deferred(driver)
	get_tree().change_scene_to_file.call_deferred("res://main.tscn")
