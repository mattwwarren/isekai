class_name UIScale
extends RefCounted

## Fixed-size local panels are authored against the desktop playtest viewport.
## Android reports the physical landscape viewport instead of that reference
## size, so leaving the panels at their authored pixels makes a phone choice
## card look like a postage stamp. Keep the scale bounded: the mobile build is
## readable at 2x, while small desktop windows retain the original layout.

const REFERENCE_WIDTH_PX := 1152.0
const MAX_SCALE := 2.0


static func factor_for_viewport(viewport_size: Vector2) -> float:
	if viewport_size.x <= 0.0:
		return 1.0
	return clampf(viewport_size.x / REFERENCE_WIDTH_PX, 1.0, MAX_SCALE)


static func centered_panel_position(
	viewport_size: Vector2, panel_size: Vector2, scale: float
) -> Vector2:
	return (viewport_size - panel_size * scale) * 0.5
