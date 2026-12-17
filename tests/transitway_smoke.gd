extends SceneTree
## Roads › Tramway draws a road for trams only (a collector whose section,
## Section.transitway, has a tram track each way and no car lane) out of a
## district collector across its blocks. It is priced with its track, takes
## land as an arterial does and keeps every street it crosses; once open,
## trams route over it and buses do not, its way carries no cars, and the
## streets crossing it stop for it.

const TestWorld = preload("res://tests/test_world.gd")
const DrawTool = preload("res://scripts/simulation/road_draw_tool.gd")
const RoadRebuild = preload("res://scripts/simulation/road_rebuild.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const SectionEdits = preload("res://scripts/simulation/section_edits.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
const Streets = preload("res://scripts/simulation/transit_streets.gd")
const Topology = preload("res://scripts/simulation/road_topology.gd")

const SEED = 8752568
const TOLERANCE_KM = 0.03
var errors: Array[String] = []


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	_rules()
	var built: Dictionary = TestWorld.build(SEED)
	var region = built["region"]
	region.dev_mode = true
	var source = null
	for link in region.road_links:
		if link.managed_neighborhood_id >= 0 and link.road_class == Roads.COLLECTOR and link.length_km > 0.15 and region.neighborhoods[link.managed_neighborhood_id].city_id == region.start_city_id:
			source = link
			break
	if source == null:
		return _finish("The start town has no district collector")
	var tram: String = Section.transitway(Section.TRAM)
	_check(Section.transit_only(tram) and Section.problems(tram).is_empty() and is_equal_approx(Section.row_m(tram), Section.TRANSITWAY_ROW_M), "a tramway section is valid and transit-only (%s)" % tram)
	var middle: Vector2 = Topology.sample(source.points, source.length_km * 0.5).point
	var tool = DrawTool.new()
	tool.road_class = Roads.COLLECTOR
	tool.section = tram
	if tool.click(region, middle, TOLERANCE_KM).kind != "started":
		return _finish("A tramway must start on a district collector")
	var direction: Vector2 = (source.points[-1] - source.points[0]).normalized().orthogonal()
	var target: Vector2 = middle + direction * 0.5
	if region.terrain.water_at(target) or region.city_id_at_point(target) < 0:
		target = middle - direction * 0.5
	var placed: Dictionary = tool.click(region, target, TOLERANCE_KM)
	if placed.kind != "segment":
		return _finish("The tramway segment was refused: %s" % placed)
	var length: float = Topology.length(placed.segment.points)
	_check(int(placed.segment.estimate) == SectionEdits.build_cost(Roads.COLLECTOR, tram, length) and int(placed.segment.estimate) > roundi(length * SectionEdits.TRAM_PER_KM), "its estimate includes the track")
	_check(placed.segment.section == tram, "the segment carries its section")
	var preview: Dictionary = RoadPlanner.link_preview(region, -1, -1, Roads.COLLECTOR, PackedVector2Array(), region.current_day_key, placed.segment.mode, placed.segment.end, {}, placed.segment.start, tram)
	_check(preview.get("ok", false), "the tramway previews: %s" % preview.get("reason", ""))
	var homes := 0
	for item in preview.get("land_impact", {}).get("neighborhoods", []):
		homes += int(item.homes)
	print("Tramway %.0f m: cost $%d, %d homes cleared" % [length * 1000.0, int(preview.get("cost", 0)), homes])
	var result: Dictionary = RoadRebuild.edit(region, built["traffic_state"], built["clock"].unix_seconds, built["flow"],
		{"kind": "road_segments", "segments": tool.take_pending(), "day_key": region.current_day_key})
	if result.get("edit_failed", false):
		return _finish("The tramway was not built: %s" % result.get("edit_outcome", result.get("reason", "")))
	var after = result["region"]
	var project = after.road_projects[-1]
	RoadPlanner.advance_day(after, project.open_day_key)
	var way_links: Array = after.road_links.filter(func(link) -> bool: return link.section == tram)
	if way_links.is_empty():
		return _finish("The opened tramway has no link with its section")
	var tramway = way_links[0]
	_check(tramway.lanes_per_direction == 0 and RoadGraph.link_capacity(tramway) < 1.0, "it carries no cars")
	var reserved: Array = after.road_reservations.filter(func(item: Dictionary) -> bool: return int(item.get("link_id", -1)) in way_links.map(func(link) -> int: return link.id))
	_check(not reserved.is_empty() and reserved.all(func(item: Dictionary) -> bool: return item.road_class == "Arterial" and item.get("section", "") == tram), "its land is reserved by its own width (%s)" % str(reserved.map(func(item: Dictionary) -> Array: return [item.road_class, item.get("section", "")])))
	# Trams route over it; buses do not.
	var city_id: int = after.start_city_id
	_check(_has_path(Streets.graph(after, city_id, Streets.TRAM), tramway.points), "trams run on the tramway")
	_check(not _has_path(Streets.graph(after, city_id, Streets.BUS), tramway.points), "buses keep off it")
	# Its ways carry no cars and have their track; crossing streets meet it.
	var reach := Rect2(tramway.points[0], Vector2.ZERO)
	for point in tramway.points:
		reach = reach.expand(point)
	var lanes = Lanes.build(Lanes.collect(after, city_id, reach.grow(0.3)), reach.get_center())
	var crossings := 0
	var stops := 0
	var ways := 0
	for way in range(lanes.way_from.size()):
		var src: Array = lanes.sources[lanes.way_source[way]]
		if int(src[0]) != 0 or not way_links.any(func(link) -> bool: return link.id == int(src[2])):
			continue
		ways += 1
		_check(lanes.way_no_cars[way] == 1 and lanes.transit_track(way, "tram") != null, "a tramway way has a tram track and no cars")
		_check(lanes.way_speed[way] > 5.0, "trams run at the street's speed on it (%.1f m/s)" % lanes.way_speed[way])
		var node: int = lanes.way_to[way]
		var classes: Array = lanes.node_arms[node].map(func(arm: Dictionary) -> String: return arm.class)
		if classes.count(Junctions.TRANSITWAY) >= 2 and classes.size() > 2:
			crossings += 1
			if lanes.node_automatic[node] in [Junctions.STOP, Junctions.SIGNALS]:
				stops += 1
	print("Tramway ways %d, crossings with streets %d (%d controlled)" % [ways, crossings, stops])
	_check(ways > 0, "the tramway is a way of the traffic layer")
	_check(crossings > 0 and stops == crossings, "streets cross it at grade and stop for it")
	# Stops on it are platforms at its kerbs; a tram line on it lays no track.
	_check(preload("res://scripts/simulation/stop_sites.gd").kind_for("Tram", Roads.COLLECTOR, 0, tram) == "kerb", "a tramway stop is at its kerb")
	var new_km: float = preload("res://scripts/simulation/transit_network.gd").new_track_km(after, tramway.points)
	_check(new_km < 0.01, "a tram line along it lays no new track (%.3f km)" % new_km)
	_finish("")


## JunctionTypes' rules for busway and tramway arms.
func _rules() -> void:
	var way: String = Junctions.TRANSITWAY
	_check(Junctions.control([way, way, Roads.LOCAL, Roads.LOCAL], Junctions.QUIET) == Junctions.STOP, "a street stops where a tramway crosses it")
	_check(Junctions.control([way, way, Roads.ARTERIAL, Roads.ARTERIAL], Junctions.QUIET) == Junctions.SIGNALS, "lights where it crosses an arterial")
	_check(Junctions.control([way, Roads.COLLECTOR, Roads.COLLECTOR], Junctions.QUIET) == Junctions.control([Roads.LOCAL, Roads.COLLECTOR, Roads.COLLECTOR], Junctions.QUIET), "its end joins a street as a side street")
	_check(Junctions.rank_of(way, [way, way, Roads.LOCAL]) > Junctions.rank_of(Roads.ARTERIAL, [way, way, Roads.LOCAL]), "across a street it goes first")


static func _has_path(graph: Dictionary, points: PackedVector2Array) -> bool:
	# An edge that runs along it (near three points of it), not one crossing it.
	var length: float = Topology.length(points)
	for edge in graph.edges:
		var path: PackedVector2Array = edge.path
		var near := 0
		for fraction in [0.3, 0.5, 0.7]:
			var point: Vector2 = Topology.sample(points, length * fraction).point
			if Topology.project(path, point).distance < 0.002:
				near += 1
		if near == 3:
			return true
	return false


func _check(ok: bool, message: String) -> void:
	if not ok:
		errors.append(message)


func _finish(message: String) -> void:
	if message != "":
		errors.append(message)
	for error in errors:
		push_error(error)
	quit(1 if not errors.is_empty() else 0)
