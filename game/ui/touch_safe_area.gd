class_name TouchSafeArea
extends RefCounted

## Converts the platform's display-pixel safe rectangle into viewport units. Pure, so notches and
## gesture bars are testable without a particular phone or Android window in the game test runner.
## Kept out of `TouchControls`, which is at its line ceiling; `TouchControls.safe_area_insets` is
## the public wrapper.


## `Vector4(left, top, right, bottom)` of the safe area inside the viewport, zero when any size is
## unusable.
static func insets(
	viewport_size: Vector2, window_size: Vector2i, safe_area: Rect2i, window_position: Vector2i
) -> Vector4:
	if (
		viewport_size.x <= 0.0
		or viewport_size.y <= 0.0
		or window_size.x <= 0
		or window_size.y <= 0
		or safe_area.size.x <= 0
		or safe_area.size.y <= 0
	):
		return Vector4.ZERO
	var scale := viewport_size / Vector2(window_size)
	var local_position := Vector2(safe_area.position - window_position) * scale
	var local_end := Vector2(safe_area.end - window_position) * scale
	var left := clampf(local_position.x, 0.0, viewport_size.x)
	var top := clampf(local_position.y, 0.0, viewport_size.y)
	var right := clampf(viewport_size.x - local_end.x, 0.0, viewport_size.x)
	var bottom := clampf(viewport_size.y - local_end.y, 0.0, viewport_size.y)
	return Vector4(left, top, right, bottom)
