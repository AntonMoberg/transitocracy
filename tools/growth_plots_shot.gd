extends SceneTree
## Screenshot of the Roads view after a loop of arterials opens beside the
## start town: the land it encloses shows as plots counting down to new
## districts (needs a graphical renderer). Saves user://growth_plots.png.

const Fixture = preload("res://tests/ui_fixture.gd")
const InfillSmoke = preload("res://tests/infill_growth_smoke.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1400, 950)
	var main = await Fixture.attach(self)
	main.playing = false
	main._on_map_mode_selected(0)
	var region = main.region
	var town: Rect2 = InfillSmoke._built_bounds(region, region.start_city_id)
	var frame: Rect2 = InfillSmoke.frame_open_land(region, region.start_city_id, 0, 1.6)
	main.map_view.refresh_dynamic()
	main.map_view.focus_bounds(frame.merge(town).grow(0.3), false)
	await Fixture.settle_map(self, main.map_view)
	for i in range(10):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://growth_plots.png")
	print("SHOT %s" % ProjectSettings.globalize_path("user://growth_plots.png"))
	quit(0)
