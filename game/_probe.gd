extends SceneTree


func _initialize() -> void:
	print("contract: ", ContractLoader != null)
	print("sink: ", EventSink != null)
	quit(0)
