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


func test_fit_to_height_keeps_the_base_scale_for_a_panel_that_fits() -> void:
	var reference := UIScale.fit_to_height(Vector2(1152.0, 648.0), Vector2(700.0, 360.0), 1.0)
	var phone := UIScale.fit_to_height(Vector2(2640.0, 1080.0), Vector2(760.0, 500.0), 2.0)

	assert_float(reference).is_equal_approx(1.0, 0.001)
	assert_float(phone).is_equal_approx(2.0, 0.001)


func test_fit_to_height_shrinks_a_tall_panel_to_the_viewport_height() -> void:
	var scale := UIScale.fit_to_height(
		Vector2(1920.0, 720.0), Vector2(760.0, 500.0), 1920.0 / 1152.0
	)

	assert_float(scale).is_equal_approx(1.44, 0.001)


func test_fit_to_height_returns_the_base_for_a_zero_height() -> void:
	var no_viewport := UIScale.fit_to_height(Vector2(1920.0, 0.0), Vector2(760.0, 500.0), 1.5)
	var no_panel := UIScale.fit_to_height(Vector2(1920.0, 720.0), Vector2(760.0, 0.0), 1.5)

	assert_float(no_viewport).is_equal_approx(1.5, 0.001)
	assert_float(no_panel).is_equal_approx(1.5, 0.001)
