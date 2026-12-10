extends SceneTree
## Draw a road in one go, as a player would: start on the town's edge road,
## click three more points and finish back on an existing road. Every click
## queues a segment at once; the background builder turns the batch into
## connected construction projects, and the ghost stays cheap enough to
## follow the mouse.

const Setup = preload("res://scripts/simulation/region_setup.gd")
const DrawTool = preload("res://scripts/simulation/road_draw_tool.gd")
const RoadRebuild = preload("res://scripts/simulation/road_rebuild.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")

const SEED = 8752568
const TOLERANCE_KM = 0.03


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var built: Dictionary = Setup.build(SEED, 0.1)
	var region = built["region"]
	region.dev_mode = true
	var edge: int = _east_edge_node(region)
	if edge < 0:
		return _fail("No arterial junction on the town's east edge")
	var origin: Vector2 = region.road_nodes[edge].position_km
	var tool = DrawTool.new()
	var first: Dictionary = tool.click(region, origin + Vector2(0.01, 0.0), TOLERANCE_KM)
	if first.kind != "started" or tool.start != origin:
		return _fail("Clicking near a junction must start the road on it: %s" % first)
	var corners: Array[Vector2] = [origin + Vector2(0.6, 0.0), origin + Vector2(0.6, 0.6), origin + Vector2(0.0, 0.62)]
	var slowest_us := 0
	for corner in corners:
		for step in range(20):
			var started: int = Time.get_ticks_usec()
			tool.hover(region, tool.start.lerp(corner, float(step + 1) / 20.0), TOLERANCE_KM)
			slowest_us = maxi(slowest_us, Time.get_ticks_usec() - started)
		var placed: Dictionary = tool.click(region, corner, TOLERANCE_KM)
		if placed.kind != "segment":
			return _fail("Segment to %s was refused: %s" % [corner, placed])
	if not tool.active or tool.pending.size() != 3:
		return _fail("Drawing must continue after each click with every segment queued")
	print("Ghost update took at most %.1f ms" % (slowest_us / 1000.0))
	if slowest_us > 16000:
		return _fail("The ghost must follow the mouse within a frame")
	# The last corner sits next to the town's edge road: finishing there joins it.
	var close: Dictionary = tool.click(region, origin + Vector2(0.0, 0.62), TOLERANCE_KM)
	if close.kind != "error" or tool.pending.size() != 3:
		return _fail("A zero-length segment must be refused")
	var snapped: Dictionary = tool.snap(region, origin + Vector2(0.0, 0.3), TOLERANCE_KM)
	if snapped.kind != "node" and snapped.kind != "road":
		print("Note: west side has no road to join at 0.3 km (%s)" % snapped.kind)
	tool.back()
	if tool.active:
		return _fail("Esc must stop drawing a straight road")
	var segments: Array = tool.take_pending()
	var projects_before: int = region.road_projects.size()
	var started_ms: int = Time.get_ticks_msec()
	var result: Dictionary = RoadRebuild.edit(region, built["traffic_state"], built["clock"].unix_seconds, built["flow"],
		{"kind": "road_segments", "segments": segments, "day_key": region.current_day_key})
	print("Building 3 segments and recalculating took %d ms; stages %s" % [Time.get_ticks_msec() - started_ms, result.get("stages_us", {})])
	if result.get("edit_failed", false):
		return _fail("Segment batch failed: %s" % result.get("edit_outcome", result.reason))
	var after = result["region"]
	var outcome: Dictionary = result["edit_outcome"]
	if int(outcome.built) != 3:
		return _fail("Expected 3 segments built: %s" % outcome)
	var projects: Array = after.road_projects.slice(projects_before)
	if projects.size() != 3:
		return _fail("Expected 3 construction projects, got %d" % projects.size())
	for index in range(1, projects.size()):
		if projects[index].from_node_id != projects[index - 1].to_node_id:
			return _fail("Segment %d does not start where segment %d ends" % [index, index - 1])
	if after.road_nodes[projects[0].from_node_id].position_km.distance_to(origin) > 0.002:
		return _fail("The first segment does not join the edge junction")
	print("Three chained segments are under construction from junction %d." % edge)
	_collector_from_district(built)


## A collector drawn from the middle of a district collector joins it there,
## and once open it is reachable from the town.
func _collector_from_district(built: Dictionary) -> void:
	var region = built["region"]
	var source = null
	for link in region.road_links:
		if link.managed_neighborhood_id >= 0 and link.road_class == Roads.COLLECTOR and link.length_km > 0.15 and region.neighborhoods[link.managed_neighborhood_id].city_id == region.start_city_id:
			source = link
			break
	if source == null:
		return _fail("The start town has no district collector")
	var middle: Vector2 = preload("res://scripts/simulation/road_topology.gd").sample(source.points, source.length_km * 0.5).point
	var tool = DrawTool.new()
	tool.road_class = Roads.COLLECTOR
	var first: Dictionary = tool.click(region, middle, TOLERANCE_KM)
	if first.kind != "started":
		return _fail("A collector must start on a district collector: %s" % first)
	var direction: Vector2 = (source.points[-1] - source.points[0]).normalized().orthogonal()
	var target: Vector2 = middle + direction * 0.5
	if region.terrain.water_at(target) or region.city_id_at_point(target) < 0:
		target = middle - direction * 0.5
	var placed: Dictionary = tool.click(region, target, TOLERANCE_KM)
	if placed.kind != "segment":
		return _fail("The collector segment was refused: %s" % placed)
	var result: Dictionary = RoadRebuild.edit(region, built["traffic_state"], built["clock"].unix_seconds, built["flow"],
		{"kind": "road_segments", "segments": tool.take_pending(), "day_key": region.current_day_key})
	if result.get("edit_failed", false) or int(result["edit_outcome"].built) != 1:
		return _fail("The collector was not built: %s" % result.get("edit_outcome", result.get("reason", "")))
	var after = result["region"]
	var project = after.road_projects[-1]
	if project.road_class != Roads.COLLECTOR:
		return _fail("The project is not a collector: %s" % project.road_class)
	RoadPlanner.advance_day(after, project.open_day_key)
	var joined = null
	for link in after.road_links:
		if link.id == source.id:
			joined = link
	var start_node: int = project.from_node_id
	var attached: bool = joined != null and (start_node in [joined.from_node_id, joined.to_node_id] or joined.junctions.any(func(j): return int(j.node_id) == start_node))
	if not attached:
		return _fail("The collector does not join the district collector it starts on")
	var rooted: PackedByteArray = preload("res://scripts/simulation/road_graph.gd").nodes_connected_to_start(after)
	if rooted[project.to_node_id] == 0:
		return _fail("The opened collector is not reachable from the town")
	print("A collector from a district collector opened and is reachable.")
	quit(0)


static func _east_edge_node(region) -> int:
	var best := -1
	for link in region.road_links:
		if link.road_class != Roads.ARTERIAL or link.managed_neighborhood_id >= 0:
			continue
		for id in [link.from_node_id, link.to_node_id]:
			var node = region.road_nodes[id]
			if node.city_id != region.start_city_id or node.is_urban_street:
				continue
			if best < 0 or node.position_km.x > region.road_nodes[best].position_km.x:
				best = id
	return best


func _fail(message: String) -> void:
	push_error(message)
	quit(1)
