extends SceneTree
## Screenshot of the enclosed-land preview while drawing a loop of arterials
## beside the start town (needs a graphical renderer). Saves
## user://enclosed_preview.png.

const Fixture = preload("res://tests/ui_fixture.gd")
const InfillSmoke = preload("res://tests/infill_growth_smoke.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1400, 950)
	var main = await Fixture.attach(self)
	main.playing = false
	main._on_map_mode_selected(0)
	main._on_road_tool_selected(1)
	main.section_tool.use_preset(preload("res://scripts/simulation/street_cross_section.gd").preset_id("Arterial", 2), "Arterial")
	var region = main.region
	var town: Rect2 = InfillSmoke._built_bounds(region, region.start_city_id)
	var frame := Rect2()
	for side in range(4):
		var candidate: Rect2 = InfillSmoke._side_frame(town, side, 1.6)
		if InfillSmoke._dry(region, candidate):
			frame = candidate
			break
	var corners := [frame.position, Vector2(frame.end.x, frame.position.y), frame.end, Vector2(frame.position.x, frame.end.y)]
	var tool = main.road_draw
	tool.active = true
	tool.start = corners[3]
	for index in range(3):
		tool.pending.append({"points": PackedVector2Array([corners[index], corners[index + 1]]), "road_class": "Arterial", "start": corners[index], "end": corners[index + 1], "guides": PackedVector2Array(), "mode": "Straight", "estimate": 0})
	# Hover just off the frame's first corner: guides pull the cursor onto it.
	var cursor: Vector2 = corners[0] + Vector2(0.012, 0.21)
	tool.hover(region, cursor, main.map_view.road_snap_tolerance_km())
	main.map_view.hover_world_position = cursor
	print("SNAP %s guides=%s" % [tool.ghost.snap, tool.ghost.get("guides", []).size() if tool.ghost.has("guides") else 0])
	tool.refresh_enclosed(region)
	main.map_view.focus_bounds(frame.merge(town).grow(0.3), false)
	await Fixture.settle_map(self, main.map_view)
	for i in range(10):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://enclosed_preview.png")
	print("SHOT %s areas=%d" % [ProjectSettings.globalize_path("user://enclosed_preview.png"), tool.enclosed.size()])
	quit(0)
