extends SceneTree
## A district street whose parking became bus lanes, seen from above at its
## end junction: its kerbs and corners follow the wider carriageway (needs a
## graphical renderer). Saves user://section_corner.png.

const UiFixture = preload("res://tests/ui_fixture.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const SectionEditsX = preload("res://scripts/simulation/section_edits.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1600, 1000)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var region = main.region
	var city_id: int = region.start_city_id
	var center: Vector2 = region.cities[city_id].center_km
	var found := {}
	var best := INF
	for neighborhood_id in region.cities[city_id].neighborhood_ids:
		var layout = region.neighborhoods[neighborhood_id].street_layout
		if layout == null:
			continue
		for edge_id in range(layout.edges.size()):
			if layout.classes[edge_id] != "Local" or layout.closed_edges.has(edge_id):
				continue
			var edge: Vector2 = layout.edges[edge_id]
			var a: Vector2 = layout.nodes[int(edge.x)]
			var b: Vector2 = layout.nodes[int(edge.y)]
			if a.distance_to(b) < 0.08 or a.distance_to(center) > best:
				continue
			best = a.distance_to(center)
			found = {"neighborhood_id": neighborhood_id, "edge_id": edge_id, "a": a, "b": b}
	var target := {"neighborhood_id": found.neighborhood_id, "edge_id": found.edge_id}
	main._navigate_to(region.city_jurisdiction_ids[city_id])
	main._on_hud_section("Roads")
	main._choose_hud_tool(6)
	var tool = main.section_tool
	tool.select(target)
	print("mode=%s target=%s visible=%s tool=%s" % [tool.mode, tool.target, tool.visible, main.road_tool_selector.get_item_text(main.road_tool_selector.selected)])
	var kinds: Array = tool.strips.map(func(strip: Array) -> String: return strip[0])
	tool.set_kind(kinds.find(Section.PARKING), Section.BUS)
	print("section %s: %s | %s | %s" % [tool.draft(), tool.problem.text, tool.summary.text, JSON.stringify(SectionEditsX.preview(region, target, tool.draft()))])
	tool.apply()
	await process_frame
	var deadline: int = Time.get_ticks_msec() + 60000
	while (main.road_rebuild_thread != null or main._region_snapshot_busy() or not region.neighborhoods[found.neighborhood_id].street_layout.sections.has(found.edge_id)) and Time.get_ticks_msec() < deadline:
		await process_frame
	region = main.region
	var built = region.neighborhoods[found.neighborhood_id].street_layout
	print("applied: %s  a=%s b=%s  status=%s" % [built.sections.get(found.edge_id, "none"), found.a, found.b, main.road_status_label.text])
	main._choose_hud_tool(0)
	main.city_view.show_city(city_id, Vector2(found.a).lerp(found.b, 0.03 / Vector2(found.a).distance_to(found.b)), 0.06)
	for frame in range(30):
		await process_frame
	await UiFixture.settle_map(self, main.map_view, 60000)
	for frame in range(120):
		await process_frame
	await RenderingServer.frame_post_draw
	root.get_texture().get_image().save_png("user://section_corner.png")
	print("saved section_corner")
	quit()
