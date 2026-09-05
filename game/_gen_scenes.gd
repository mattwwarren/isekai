extends SceneTree

const ACTOR_PROPS := [
	".:position",
	".:velocity",
	".:hp",
	".:will",
	".:disposition",
	".:owner_peer_id",
	".:height_layer",
	"StaminaComponent:current",
]


func _script(path: String) -> GDScript:
	return load("res://%s" % path) as GDScript


func _initialize() -> void:
	_save(_player(), "res://scenes/player_actor.tscn")
	_save(_enemy(), "res://scenes/enemy_square.tscn")
	_save(_arena(), "res://scenes/arena.tscn")
	print("gen_scenes: ok")
	quit(0)


func _save(root: Node, path: String) -> void:
	var packed := PackedScene.new()
	var error := packed.pack(root)
	if error != OK:
		push_error("pack %s failed: %d" % [path, error])
		quit(1)
		return
	error = ResourceSaver.save(packed, path)
	if error != OK:
		push_error("save %s failed: %d" % [path, error])
		quit(1)
	root.free()


func _adopt(root: Node, child: Node, child_name: String) -> Node:
	child.name = child_name
	root.add_child(child)
	child.owner = root
	return child


func _replication_config(props: Array) -> SceneReplicationConfig:
	var config := SceneReplicationConfig.new()
	for prop in props:
		var np := NodePath(prop)
		config.add_property(np)
		config.property_set_spawn(np, true)
		config.property_set_replication_mode(np, SceneReplicationConfig.REPLICATION_MODE_ALWAYS)
	return config


func _body_bits(root: CharacterBody2D, color: Color) -> void:
	var shape := RectangleShape2D.new()
	shape.size = Vector2(24, 24)
	var collision := CollisionShape2D.new()
	collision.shape = shape
	_adopt(root, collision, "CollisionShape2D")

	var visual := ColorRect.new()
	visual.color = color
	visual.size = Vector2(24, 24)
	visual.position = Vector2(-12, -12)
	visual.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_adopt(root, visual, "Body")

	_adopt(root, _script("actors/movement_component.gd").new(), "MovementComponent")
	_adopt(root, _script("actors/stamina_component.gd").new(), "StaminaComponent")
	_adopt(root, _script("actors/verb_controller.gd").new(), "VerbController")

	var synchronizer := MultiplayerSynchronizer.new()
	synchronizer.replication_config = _replication_config(ACTOR_PROPS)
	_adopt(root, synchronizer, "MultiplayerSynchronizer")


func _player() -> Node:
	var root: CharacterBody2D = _script("actors/player_actor.gd").new()
	root.name = "PlayerActor"
	_body_bits(root, Color(0.85, 0.87, 0.9))
	return root


func _enemy() -> Node:
	var root: CharacterBody2D = _script("actors/enemy_square.gd").new()
	root.name = "EnemySquare"
	_body_bits(root, Color(0.72, 0.24, 0.28))
	var bar := ProgressBar.new()
	bar.min_value = 0.0
	bar.max_value = 1.0
	bar.step = 0.01
	bar.show_percentage = false
	bar.size = Vector2(32, 5)
	bar.position = Vector2(-16, -24)
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_adopt(root, bar, "TelegraphBar")
	return root


func _arena() -> Node:
	var root: Node2D = _script("scenes/arena.gd").new()
	root.name = "Arena"
	_adopt(root, Node2D.new(), "Actors")
	var spawner := MultiplayerSpawner.new()
	spawner.spawn_path = NodePath("../Actors")
	spawner.add_spawnable_scene("res://scenes/player_actor.tscn")
	spawner.add_spawnable_scene("res://scenes/enemy_square.tscn")
	_adopt(root, spawner, "ActorSpawner")
	return root
