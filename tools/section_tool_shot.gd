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
	main._choose_hud_tool(9)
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
	quit()
