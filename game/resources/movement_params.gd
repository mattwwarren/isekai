class_name MovementParams
extends Resource

## Momentum movement's tunables (D-MOVE). Speeds are px/s, accelerations px/s².

@export var walk_accel: float = 1800.0
@export var walk_max_speed: float = 220.0
@export var sprint_max_speed: float = 340.0
@export var sprint_stamina_cost_per_s: float = 4.0
@export var sneak_max_speed: float = 110.0
@export var sneak_perception_multiplier: float = 0.5
@export var crouch_perception_multiplier: float = 0.5
@export var ground_friction: float = 1400.0
## How far an actor notices another one — the radius behind `enemies_in_range`
## and an Event's observer list.
@export var perception_range: float = 320.0
