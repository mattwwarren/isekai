class_name HordeGroupAction
extends RefCounted

## One clock entry of a horde (D-GROUP): every hostile of one archetype and speed
## band due at the same tick. For scheduling and display only — each member still
## prepares and resolves its own strike.

var archetype := ""
var members: Array[EnemySquare] = []


func count() -> int:
	return members.size()
