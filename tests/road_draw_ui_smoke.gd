extends SceneTree
## The road tool in the running game: clicks queue segments without blocking a
## frame, drawing carries on while the background builder works, every queued
## segment becomes a project, and Esc stops drawing.

const Fixture = preload("res://tests/ui_fixture.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = await Fixture.attach(self)
	main.playing = false
	main.dev_mode_enabled = true
	main.region.dev_mode = true
	main._on_map_mode_selected(0)
	main._on_road_tool_selected(1)
	if main.road_tool_selector.get_item_text(main.road_tool_selector.selected) != "Road" or not main.road_draw_selector.visible or main.road_build_button.visible or not main.road_design.visible:
		errors.append("The Road tool must show its class and lanes, drawing modes and no Build button")
	# Arterial draws an arterial of two lanes each way, a lane count as chosen.
	main.road_class_selector.select(1)
	main.road_class_selector.item_selected.emit(1)
	if main.road_draw.road_class != "Arterial" or main.road_draw.drawn_lanes() != 2:
		errors.append("Arterial must draw an arterial of two lanes each way: %s %d" % [main.road_draw.road_class, main.road_draw.drawn_lanes()])
	main.road_lanes_spin.value = 3
	if main.road_draw.drawn_lanes() != 3:
		errors.append("The lane count must reach the roads drawn")
	main.road_lanes_spin.value = 2
	var origin_id: int = _edge_node(main.region)
	if origin_id < 0:
		return _finish(["No arterial junction to start from"])
	var origin: Vector2 = main.region.road_nodes[origin_id].position_km
	# In town, main roads keep to the town grid in whole 40 m cells.
	var town: int = main.region.city_id_at_point(origin)
	var axis: Vector2 = main.region.cities[town].get("street_axis", Vector2.RIGHT).normalized() if town >= 0 else Vector2.RIGHT
	var first_leg: Vector2 = axis * 0.52
	var second_leg: Vector2 = axis.orthogonal() * 0.52
	var projects: int = main.region.road_projects.size()
	var slowest := 0.0
	for point in [origin, origin + first_leg, origin + first_leg + second_leg]:
		var started: int = Time.get_ticks_usec()
		main._on_road_draw_clicked(point, 0.03)
		slowest = maxf(slowest, (Time.get_ticks_usec() - started) / 1000.0)
		await process_frame
	print("Slowest road click handler: %.2f ms" % slowest)
	if slowest > 33.4:
		errors.append("A road click blocked the frame for %.1f ms" % slowest)
	# The last click may snap to a road or junction within the tolerance.
	if not main.road_draw.active or main.road_draw.start.distance_to(origin + first_leg + second_leg) > 0.031:
		errors.append("Drawing must carry on from the last placed point")
	if main.road_draw.sent.size() + main.road_draw.pending.size() != 2:
		errors.append("Both segments must be queued at once, got %d" % (main.road_draw.sent.size() + main.road_draw.pending.size()))
	var off_grid: Dictionary = main.map_view.road_draw.hover(main.region, origin + first_leg + second_leg + axis.rotated(0.4) * 0.3, 0.03)
	var heading: Vector2 = off_grid.cursor - main.road_draw.start
	if town >= 0 and off_grid.snap == "grid":
		var steps: float = axis.angle_to(heading) / (PI / 4.0)
		if absf(steps - roundf(steps)) > 0.01 or absf(heading.length() / 0.04 - roundf(heading.length() / 0.04)) > 0.01:
			errors.append("A main road in town left the grid: %.1f° off, %.0f m" % [rad_to_deg(axis.angle_to(heading)), heading.length() * 1000.0])
	main.map_view.queue_redraw()
	await process_frame
	var deadline: int = Time.get_ticks_msec() + 120000
	while (main.road_rebuild_thread != null or not main.road_draw.pending.is_empty() or not main.road_draw.sent.is_empty()) and Time.get_ticks_msec() < deadline:
		await process_frame
	if main.region.road_projects.size() != projects + 2:
		errors.append("Expected 2 new projects, got %d (%s)" % [main.region.road_projects.size() - projects, main.road_status_label.text])
	if not main.road_draw.active:
		errors.append("Finishing construction planning must not stop the road being drawn")
	main._dismiss_hud()
	if main.road_draw.active:
		errors.append("Esc must stop drawing")
	print("Status after drawing: %s" % main.road_status_label.text)
	_finish(errors)


static func _edge_node(region) -> int:
	var best := -1
	for link in region.road_links:
		if link.road_class != Roads.ARTERIAL or link.managed_neighborhood_id >= 0:
			continue
		for id in [link.from_node_id, link.to_node_id]:
			var node = region.road_nodes[id]
			if node.is_urban_street:
				continue
			if best < 0 or node.position_km.x > region.road_nodes[best].position_km.x:
				best = id
	return best


func _finish(found) -> void:
	if not found.is_empty():
		push_error("; ".join(found))
	quit(1 if not found.is_empty() else 0)
