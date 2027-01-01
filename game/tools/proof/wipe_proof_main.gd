extends Node

## Entry point for one process of `scripts/wipe-proof.sh` (#1322). Boots the
## driver under the tree root, where it survives the scene change and a client's
## own restart, and hands control to the real game, as `play_main.gd` does. The
## game's launch switches ride after `--` as usual; the proof's own role arrives
## in the environment, so the game's command line gains nothing.


## Nobody is at the keys to answer the opening cards or the First Loan, except in
## the loan scenarios (#1319), where the driver answers it.
func _ready() -> void:
	GameBootstrap.suppress_intro = OS.get_environment("WIPE_PROOF_LOAN") != "1"
	var driver := Node.new()
	driver.name = "WipeProofDriver"
	driver.set_script(load("res://tools/proof/wipe_proof_driver.gd"))
	get_tree().root.add_child.call_deferred(driver)
	get_tree().change_scene_to_file.call_deferred("res://main.tscn")
