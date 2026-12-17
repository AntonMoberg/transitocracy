extends SceneTree
## A wide road drawn from a district collector (four car lanes, a planted
## median, a bike lane and a bus lane each way on 42 m), opened and seen in
## 3D, selected in the Street section tool, and at each end from above
## (needs a graphical renderer). Saves user://wide_road*.png.

const UiFixture = preload("res://tests/ui_fixture.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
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
	main._navigate_to(region.city_jurisdiction_ids[city_id])
	main._on_hud_section("Roads")
	main._choose_hud_tool(1)
	var designer = main.section_tool
	var side: Array = [[Section.MEDIAN, 0.35]]
	for lane in range(4):
		side.append([Section.CAR, 3.0])
	side.append_array([[Section.MEDIAN, 1.2], [Section.BIKE, 1.8], [Section.BUS, 3.0], [Section.KERB, Section.KERB_M], [Section.VERGE, 0.8], [Section.SIDEWALK, 1.5]])
	designer.sides = [side.duplicate(true), side.duplicate(true)]
	designer.row_m = 42.0
	designer.role = "Collector"
	designer._changed()
	print("drawing %s" % main.road_draw.section)
	# From the middle of the district collector nearest the centre, out
	# across open land.
	var best = null
	for link in region.road_links:
		if link.managed_neighborhood_id >= 0 and link.road_class == "Collector" and link.length_km > 0.15:
			var middle: Vector2 = Topology.sample(link.points, link.length_km * 0.5).point
			if best == null or middle.distance_to(center) < best[1].distance_to(center):
				best = [link, middle]
	var start: Vector2 = best[1]
	var across: Vector2 = (best[0].points[-1] - best[0].points[0]).normalized().orthogonal()
	var target: Vector2 = start + across * 0.3
	if region.city_id_at_point(target) < 0 or region.terrain.water_at(target):
		target = start - across * 0.3
	var projects: int = region.road_projects.size()
	for point in [start, target]:
		main._on_road_draw_clicked(point, 0.03)
		await process_frame
	var deadline: int = Time.get_ticks_msec() + 120000
	while (main.road_rebuild_thread != null or not main.road_draw.pending.is_empty() or not main.road_draw.sent.is_empty()) and Time.get_ticks_msec() < deadline:
		await process_frame
	main._dismiss_hud()
	region = main.region
	print("projects %d -> %d: %s" % [projects, region.road_projects.size(), main.road_status_label.text])
	for project in region.road_projects:
		RoadPlanner.advance_day(region, project.open_day_key)
	region.road_geometry_revision += 1
	await process_frame
	region = main.region
	main._choose_hud_tool(0)
	var heading: Vector2 = (target - start).normalized()
	main.city_view.show_city(city_id, start + heading * 0.03, 0.12)
	for frame in range(30):
		await process_frame
	await UiFixture.settle_map(self, main.map_view, 60000)
	var renderer = main.map_view.chunk_renderer
	var wait_until: int = Time.get_ticks_msec() + 60000
	while (not renderer.is_settled() or renderer.requested_signature != renderer.signature()) and Time.get_ticks_msec() < wait_until:
		await process_frame
	while (main.city_view.street_thread != null or not main.city_view.street_key.begins_with("%d:" % renderer.source.get("epoch", -1))) and Time.get_ticks_msec() < wait_until:
		await process_frame
	for frame in range(120):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://wide_road_top.png")
	print("source features %d, roads %d" % [renderer.source.get("features", []).size(), renderer.source.get("features", []).filter(func(f) -> bool: return String(f.get("identity", "")).begins_with("road:")).size()])
	main.set_3d_view(true)
	main.city_view.show_city(city_id, start + heading * 0.04, 0.1)
	main.city_view.yaw = heading.angle() + PI * 0.5
	for frame in range(180):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://wide_road.png")
	print("saved wide_road")
	# As the Street section tool sees it: the road selected.
	main._choose_hud_tool(6)
	for link in main.region.road_links:
		if link.section.begins_with("s:42:"):
			main._on_road_link_clicked(link.id, Topology.sample(link.points, link.length_km * 0.5).point)
	for frame in range(120):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://wide_road_selected.png")
	print("saved wide_road_selected")
	# Each end from above.
	main.set_3d_view(false)
	for link in main.region.road_links:
		if link.section.begins_with("s:42:"):
			for end in range(2):
				main.city_view.show_city(city_id, link.points[0] if end == 0 else link.points[-1], 0.1)
				for frame in range(120):
					await process_frame
				await RenderingServer.frame_post_draw
				root.get_texture().get_image().save_png("user://wide_road_end%d.png" % end)
	print("saved ends")
	quit()
