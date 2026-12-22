extends SceneTree
## Startup opens the main menu; the in-game HUD carries only pause and four speeds.
## Run with a graphical renderer to save screenshots.

const UiFixture = preload("res://tests/ui_fixture.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1920, 1080)
	var main = load("res://scenes/main.tscn").instantiate()
	root.add_child(main)
	for step in range(4): await process_frame
	_check(main.main_menu.visible and main.region == null, "startup shows the main menu")
	_check(not main.main_menu.continue_button.visible, "Continue is hidden before a state exists")
	await _capture("main_menu")
	main.seed_input.value = 1729
	main.main_menu.start_button.pressed.emit()
	while main.generation_start_pending or main.generation_thread != null or main.generation_render_pending:
		await process_frame
	_check(main.region != null and main.region.generation_seed == 1729, "Create state uses the chosen seed")
	_check(main.speed_controls.is_visible_in_tree() and not main.mode_selector.is_visible_in_tree(), "the HUD shows speeds, not simulation modes")
	_check(not main.seed_input.is_visible_in_tree(), "world setup stays out of the HUD")
	_check(main.speed_controls.speed_buttons.size() == 5, "five speeds: 1×, 5×, 10×, 20×, 100×")
	main._set_speed(0)
	_check(is_equal_approx(main.speed_multiplier * 3600.0, 60.0), "the normal speed runs a game minute a second (%.0f s)" % (main.speed_multiplier * 3600.0))
	main._set_speed(3)
	_check(is_equal_approx(main.speed_multiplier * 3600.0, 1200.0) and is_equal_approx(main.street_pace(), 20.0), "the fastest runs twenty minutes a second, its streets twenty times as fast")
	main._set_speed(4)
	_check(is_equal_approx(main.speed_multiplier * 3600.0, 6000.0) and is_equal_approx(main.street_pace(), 100.0), "100× runs a hundred minutes a second, its streets a hundred times as fast")
	main._set_speed(2)
	_check(main.speed_level == 2 and main.simulation_mode == main.SPEED_PRESETS[2][0], "a speed picks its simulation mode")
	main._on_jurisdiction_selected(main.region.city_jurisdiction_ids[0])
	_check(main.speed_level == 2 and not main.speed_controls.speed_buttons[2].disabled, "every speed stays available in a city")
	main._dismiss_hud()
	main._dismiss_hud()
	_check(main.hud.section == "Menu", "Escape with nothing open shows the in-game menu")
	await _capture("hud_menu")
	main._open_main_menu()
	_check(main.main_menu.visible and main.main_menu.continue_button.visible and not main.playing, "Main menu pauses and offers Continue")
	await _capture("main_menu_continue")
	main.main_menu.continue_requested.emit()
	_check(not main.main_menu.visible and main.playing, "Continue resumes play")
	if failures == 0:
		print("Main menu smoke checks passed. Screenshots in ", ProjectSettings.globalize_path("user://"))
	quit(1 if failures > 0 else 0)


func _capture(name: String) -> void:
	for step in range(3): await process_frame
	if DisplayServer.get_name() == "headless":
		return
	root.get_texture().get_image().save_png("user://%s.png" % name)


func _check(condition: bool, description: String) -> void:
	if not condition:
		failures += 1
		push_error(description)
