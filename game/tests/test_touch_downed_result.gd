extends GdUnitTestSuite

## The touch surface's downed-result line (#992): `DownedPanel`'s own text, one
## line under the keep row in the top-left band, clipped and never wrapped, and
## drawn only while the body is downed. Pure geometry through `TouchKeepLayout`'s
## numbers; no node is needed.

const SIZE := Vector2(1152.0, 648.0)
const NO_INSETS := Vector4.ZERO


func _font() -> Font:
	return ThemeDB.fallback_font


func test_no_line_when_the_body_is_not_downed() -> void:
	assert_str(TouchDownedResult.line(null)).is_empty()


func test_no_block_for_empty_text() -> void:
	var block := TouchDownedResult.block(_font(), "", SIZE, NO_INSETS, DownedKeepRow.new())
	assert_dict(block).is_empty()


func test_the_block_sits_under_the_band_when_the_keep_row_is_hidden() -> void:
	var block := TouchDownedResult.block(
		_font(), "Strike landed. Paid max HP.", SIZE, NO_INSETS, DownedKeepRow.new()
	)
	assert_float(float(block["top"])).is_equal_approx(
		TouchKeepLayout.BAND_BOTTOM_PX + TouchKeepLayout.TEXT_GAP_PX, 0.01
	)
	assert_float(float(block["right"])).is_less_equal(520.0)


func test_no_block_under_the_band_on_a_phone_where_the_band_carries_the_line() -> void:
	# #1197: in the phone's row mode the result is part of the status band's one line.
	var phone := Vector2(844.0, 390.0)
	var guarded := Vector4(0.0, 0.0, 0.0, 84.0)
	assert_bool(TouchTopRow.applies(phone, guarded)).is_true()
	(
		assert_dict(TouchDownedResult.block(_font(), "x", phone, guarded, DownedKeepRow.new()))
		. is_empty()
	)
	(
		assert_dict(TouchDownedResult.block(_font(), "x", SIZE, NO_INSETS, DownedKeepRow.new()))
		. is_not_empty()
	)


func test_over_long_text_is_clipped_with_an_ellipsis_not_wrapped() -> void:
	var long_text := "word ".repeat(80)
	var block := TouchDownedResult.block(_font(), long_text, SIZE, NO_INSETS, DownedKeepRow.new())
	assert_str(String(block["text"])).ends_with(TouchKeepLayout.ELLIPSIS)
	assert_float(float(block["right"])).is_less_equal(520.0)
