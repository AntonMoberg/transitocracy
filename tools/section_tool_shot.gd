extends SceneTree
## The Street section tool open on a town collector whose parking became a
## bus lane (needs a graphical renderer). Saves user://section_tool.png and,
## once applied, user://section_tool_built.png (the 3D street).

const UiFixture = preload("res://tests/ui_fixture.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1600, 1000)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var region = main.region
	var city_id: int = region.start_city_id
	var collector = null
	for link in region.road_links:
		if link.road_class == "Collector" and link.lanes_per_direction == 1 and link.length_km > 0.2 and link.points[0].distance_to(region.cities[city_id].center_km) < 1.5:
			collector = link
			break
	main._navigate_to(region.city_jurisdiction_ids[city_id])
	main._on_hud_section("Roads")
	# Roads › Road: designing a tram avenue, its tram track selected.
	main._choose_hud_tool(1)
	var designer = main.section_tool
	designer.use_preset(designer.preset_list()[3][2], designer.preset_list()[3][1])
	designer.selected = 1
	designer._refresh()
	for frame in range(30):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://road_tool.png")
	print("saved road_tool (%s)" % designer.draft())
	main._choose_hud_tool(6)
	main._on_road_link_clicked(collector.id, collector.points[0])
	var tool = main.section_tool
	var kinds: Array = tool.strips.map(func(strip: Array) -> String: return strip[0])
	tool.set_kind(kinds.find(Section.PARKING), Section.BUS)
	tool.set_width(kinds.find(Section.PARKING), Section.PARKING_M)
	var middle: Vector2 = collector.points[0].lerp(collector.points[-1], 0.5)
	main.city_view.show_city(city_id, middle, 0.12)
	for frame in range(90):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://section_tool.png")
	print("saved section_tool (%s)" % tool.draft())
	tool.apply()
	await process_frame
	while main.road_rebuild_thread != null or main._region_snapshot_busy():
		await process_frame
	for frame in range(120):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://section_tool_built.png")
	print("saved section_tool_built")
	# Then, unmirrored, a bus lane on one side and two car lanes with parking
	# on the other, on land the road takes, seen up close in 3D.
	tool.mirror_box.button_pressed = false
	tool.sides = [
		[[Section.MEDIAN, 0.35], [Section.CAR, Section.LANE_M], [Section.BUS, Section.LANE_M], [Section.BIKE, Section.BIKE_M], [Section.KERB, Section.KERB_M], [Section.VERGE, 0.8], [Section.SIDEWALK, 2.0]],
		[[Section.MEDIAN, 0.35], [Section.CAR, Section.LANE_M], [Section.BUS, Section.LANE_M], [Section.KERB, Section.KERB_M], [Section.VERGE, 0.8], [Section.SIDEWALK, 2.0]],
	]
	tool.row_m = 25.0
	tool.selected = 2
	tool.selected_side = 0
	tool._refresh()
	for frame in range(30):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://section_tool_sides.png")
	tool._refresh()
	print("one-sided: %s  %s" % [tool.draft(), tool.summary.text])
	tool.apply()
	await process_frame
	while main.road_rebuild_thread != null or main._region_snapshot_busy():
		await process_frame
	main.set_3d_view(true)
	var view = main.city_view
	view.show_city(city_id, middle, 0.09)
	view.yaw = (collector.points[-1] - collector.points[0]).angle() + PI * 0.5
	for frame in range(60):
		await process_frame
	await UiFixture.settle_map(self, main.map_view, 60000)
	# The map republishes its street features; the 3D streets follow.
	var renderer = main.map_view.chunk_renderer
	var deadline: int = Time.get_ticks_msec() + 60000
	while (not renderer.is_settled() or renderer.requested_signature != renderer.signature()) and Time.get_ticks_msec() < deadline:
		await process_frame
	while (main.city_view.street_thread != null or not main.city_view.street_key.begins_with("%d:" % renderer.source.get("epoch", -1))) and Time.get_ticks_msec() < deadline:
		await process_frame
	for frame in range(120):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://section_tool_3d.png")
	print("saved section_tool_3d")
	# Its end junction from above: the kerbs at the corners.
	main.set_3d_view(false)
	view.show_city(city_id, collector.points[0].lerp(collector.points[1], 0.03 / maxf(0.03, collector.points[0].distance_to(collector.points[1]))), 0.05)
	for frame in range(120):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://section_tool_corner.png")
	print("saved section_tool_corner")
	main.set_3d_view(true)
	main.set_3d_view(false)
	for frame in range(120):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://section_tool_map.png")
	quit()
