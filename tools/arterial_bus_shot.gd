extends SceneTree
## An arterial given a bus lane each side in the Street section tool, the
## tile dropped past its sidewalk (it lands inside the kerb, in its reserve
## lawn), applied and seen from above (needs a graphical renderer). Saves
## user://arterial_bus.png.

const UiFixture = preload("res://tests/ui_fixture.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const Topology = preload("res://scripts/simulation/road_topology.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1600, 1000)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	main.dev_mode_enabled = true
	main.region.dev_mode = true
	var region = main.region
	var city_id: int = region.start_city_id
	var center: Vector2 = region.cities[city_id].center_km
	var arterial = null
	for link in region.road_links:
		if link.road_class == "Arterial" and link.section == "" and link.length_km > 0.15 and (arterial == null or link.points[0].distance_to(center) < arterial.points[0].distance_to(center)):
			arterial = link
	main._navigate_to(region.city_jurisdiction_ids[city_id])
	main._on_hud_section("Roads")
	main._choose_hud_tool(6)
	var tool = main.section_tool
	main._on_road_link_clicked(arterial.id, arterial.points[0])
	for frame_index in range(10):
		await process_frame
	var frame: Dictionary = tool._frame()
	var spans: Array = tool._spans()
	var y: float = frame.top + frame.height * 0.5
	tool._drop_tile(Vector2(frame.middle + float(spans[-1][1]) * frame.scale + 2.0, y), {"section_strip": Section.BUS})
	print("section %s | %s | %s" % [tool.draft(), tool.problem.text, tool.summary.text.replace("\n", " / ")])
	tool.apply()
	var deadline: int = Time.get_ticks_msec() + 60000
	await process_frame
	while (main.road_rebuild_thread != null or main._region_snapshot_busy() or main.region.road_links[main.region.road_links.find(arterial)].section == "") and Time.get_ticks_msec() < deadline:
		await process_frame
	var middle: Vector2 = Topology.sample(arterial.points, arterial.length_km * 0.5).point
	main.city_view.show_city(city_id, middle, 0.12)
	for frame_index in range(30):
		await process_frame
	await UiFixture.settle_map(self, main.map_view, 60000)
	for frame_index in range(150):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://arterial_bus.png")
	print("saved arterial_bus")
	quit()
