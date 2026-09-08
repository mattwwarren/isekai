class_name PhysicsLayers
extends RefCounted

## Actors and the room occupy separate bits so a dodge can pass through a body
## without passing through the walls around it.

const WALL := 1
const ACTOR := 2
const ACTOR_AND_WALL := ACTOR | WALL
