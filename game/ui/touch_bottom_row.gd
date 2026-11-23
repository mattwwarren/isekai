class_name TouchBottomRow
extends RefCounted

## The phone bottom row (#1194): geometry, scale, pager targets, hit test and drawing for the one
## row of action circles and the downed keep row's pager. STUB: inert returns, filled by the
## implementation commit.

const PAGER_W_PX := UITokens.BUTTON_HEIGHT_TOUCH
const PAGER_GAP_PX := float(UITokens.SPACE_2)
const HOSTILE_REACH_PX := (
	12.0 * PlayerCameraRig.CAMERA_ZOOM_MULTIPLIER * PlayerCameraRig.CAMERA_MAX_ZOOM
	+ float(UITokens.SPACE_1)
)
const ROW_BOTTOM_PX := TouchControls.BUTTON_BOTTOM_MARGIN_PX


static func scale_for(_viewport: Vector2, _insets: Vector4, _bottom_margin: float) -> float:
	return 1.0


static func stick_center(_viewport: Vector2, _insets: Vector4, _bottom_margin: float) -> Vector2:
	return Vector2.ZERO


static func baseline_y(_viewport: Vector2, _insets: Vector4, _bottom_margin: float) -> float:
	return 0.0


static func circle_top_y(_viewport: Vector2, _insets: Vector4, _bottom_margin: float) -> float:
	return 0.0


static func pager_rect(_viewport: Vector2, _insets: Vector4, _bottom_margin: float) -> Rect2:
	return Rect2()


static func row_rect(_viewport: Vector2, _insets: Vector4, _bottom_margin: float) -> Rect2:
	return Rect2()


static func pager_disc(_viewport: Vector2, _insets: Vector4, _bottom_margin: float) -> Dictionary:
	return {}


static func keep_row_rect(_size: Vector2, _insets: Vector4) -> Rect2:
	return Rect2()


static func hit_at(
	_controls: TouchControls, _at: Vector2, _social: String, _payer: Dictionary, _button: String
) -> Dictionary:
	return {}


static func keep_entries(
	_pager: TouchPager, row: DownedKeepRow, _size: Vector2, _insets: Vector4
) -> Array[Dictionary]:
	return row.entries()


static func claims(_controls: TouchControls, _at: Vector2) -> bool:
	return false


static func list_open(_controls: TouchControls) -> bool:
	return false


static func draw_pager(
	_canvas: Control,
	_font: Font,
	_rect: Rect2,
	_page: int,
	_count: int,
	_back: bool,
	_draw_label: Callable
) -> void:
	pass


static func draw_pagers(_controls: TouchControls, _font: Font, _draw_label: Callable) -> void:
	pass
