extends SceneTree
## Screenshot of the start town as founded (needs a graphical renderer).
## Arguments: -- seed=N. Saves user://town_<seed>.png.

const Fixture = preload("res://tests/ui_fixture.gd")
const InfillSmoke = preload("res://tests/infill_growth_smoke.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var seed_value := 1729
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="):
			seed_value = int(argument.substr(5))
	root.size = Vector2i(1400, 950)
	var main = await Fixture.attach(self, seed_value)
	main.playing = false
	main._on_map_mode_selected(0)
	var town: Rect2 = InfillSmoke._built_bounds(main.region, main.region.start_city_id)
	main.map_view.focus_bounds(town.grow(0.4), false)
	await Fixture.settle_map(self, main.map_view)
	for i in range(10):
		await process_frame
	await RenderingServer.frame_post_draw
	var path := "user://town_%d.png" % seed_value
	root.get_texture().get_image().save_png(path)
	print("SHOT %s" % ProjectSettings.globalize_path(path))
	quit(0)
