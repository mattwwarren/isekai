extends GdUnitTestSuite


func test_ui_scale_stays_at_one_for_the_reference_viewport() -> void:
	assert_float(UIScale.factor_for_viewport(Vector2(1152.0, 648.0))).is_equal_approx(1.0, 0.001)


func test_ui_scale_reaches_two_on_the_phone_viewport() -> void:
	assert_float(UIScale.factor_for_viewport(Vector2(2640.0, 1080.0))).is_equal_approx(2.0, 0.001)


func test_ui_scale_does_not_make_a_panel_leave_the_phone_viewport() -> void:
	var viewport := Vector2(2640.0, 1080.0)
	var panel := Vector2(780.0, 470.0)
	var position := UIScale.centered_panel_position(viewport, panel, 2.0)

	assert_vector(position).is_equal_approx(Vector2(540.0, 70.0), Vector2.ONE * 0.001)
