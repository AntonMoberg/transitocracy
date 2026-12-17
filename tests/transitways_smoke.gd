extends SceneTree
## Bus and tram rights of way (Transitways): one is built across blocks from
## a street to a street, clearing its land; lines of its mode route over it
## and stop on it; it joins the streets at its ends and crosses them at
## grade; the timetable drives it out of traffic and the vehicles can follow
## it; it can't go while a line runs on it.

const TestWorld = preload("res://tests/test_world.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const TransitStreets = preload("res://scripts/simulation/transit_streets.gd")
const Transitways = preload("res://scripts/simulation/transitways.gd")
const Times = preload("res://scripts/simulation/transit_times.gd")
const Routes = preload("res://scripts/simulation/transit_routes.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
const StopSites = preload("res://scripts/simulation/stop_sites.gd")
const RoadLand = preload("res://scripts/simulation/road_land.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const LineSmoke = preload("res://tests/transit_line_smoke.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


## Two points on streets of the city, 300 to 600 m apart, where the streets
## between them go well round: a right of way between them is a short cut.
static func shortcut(region, city_id: int) -> Array:
	var graph: Dictionary = TransitStreets.graph(region, city_id, TransitNetwork.TRAM)
	var middles: Array = []
	for edge in graph.edges:
		if float(edge.length) > 0.08 and String(edge["class"]) != Roads.TRANSITWAY:
			middles.append(TransitStreets._point_at(edge.path, float(edge.length) * 0.5))
	var best: Array = []
	var best_ratio := 1.3
	var tried := 0
	for a in range(0, middles.size(), 3):
		for b in range(a + 1, middles.size(), 2):
			var span: float = middles[a].distance_to(middles[b])
			if span < 0.3 or span > 0.6:
				continue
			tried += 1
			if tried > 400:
				return best
			var from: Dictionary = TransitStreets.snap(graph, middles[a])
			var to: Dictionary = TransitStreets.snap(graph, middles[b])
			var way: Dictionary = TransitStreets.route(graph, from, to)
			if way.is_empty():
				continue
			var ratio: float = float(way.length) / span
			if ratio > best_ratio and Transitways.preview(region, TransitNetwork.TRAM, PackedVector2Array([middles[a], middles[b]]), city_id).ok:
				best_ratio = ratio
				best = [middles[a], middles[b]]
	return best


func _run() -> void:
	var built: Dictionary = TestWorld.build(1729)
	var region = built.region
	var city_id: int = LineSmoke.busiest_city(region)
	region.dev_mode = false
	var treasury_owner = region.jurisdictions[region.city_jurisdiction_ids[city_id]]
	treasury_owner.treasury = 1.0e9

	var ends: Array = shortcut(region, city_id)
	_check(not ends.is_empty(), "two streets with a short cut between them")
	if ends.is_empty():
		quit(1)
		return
	var points: PackedVector2Array = Transitways.path_for(TransitNetwork.TRAM, ends)
	var plan: Dictionary = Transitways.preview(region, TransitNetwork.TRAM, points, city_id)
	_check(plan.ok and float(plan.cost) > float(plan.build_cost) * 0.99 and float(plan.build_cost) > 0.0, "the preview prices its building and land ($%d, of it $%d building)" % [roundi(plan.get("cost", 0.0)), roundi(plan.get("build_cost", 0.0))])
	print("tramway %.0f m, %d street crossings, %d homes and %d jobs in the way" % [plan.km * 1000.0, plan.crossings, plan.homes, plan.jobs])
	var before: float = treasury_owner.treasury
	var result: Dictionary = Transitways.build(region, TransitNetwork.TRAM, points, city_id, 0)
	_check(result.ok and region.transitways.size() == 1, "it is built (%s)" % result.get("reason", ""))
	_check(is_equal_approx(before - treasury_owner.treasury, float(plan.cost)), "building pays for it")
	var middle: Vector2 = Transitways._point_at(points, Transitways.length_km(points) * 0.5)
	_check(RoadLand.contains_reserved(region, middle), "its land is reserved: nothing is built on it again")

	# The tram graph runs over it, joined to the streets at its ends; the bus
	# graph leaves it out.
	var tram_graph: Dictionary = TransitStreets.graph(region, city_id, TransitNetwork.TRAM)
	var on_way: Array = tram_graph.edges.filter(func(edge: Dictionary) -> bool: return String(edge["class"]) == Roads.TRANSITWAY)
	_check(not on_way.is_empty(), "the tram graph has the right of way (%d pieces)" % on_way.size())
	# (Streets along its land are closed when it is built: count again.)
	var crossings: int = Transitways.crossings(points, Transitways.street_paths(region, city_id)).size()
	_check(on_way.size() == crossings + 1, "cut where streets cross it (%d pieces for %d crossings)" % [on_way.size(), crossings])
	for end in ends:
		var node: int = -1
		for index in range(tram_graph.points.size()):
			if tram_graph.points[index].distance_to(end) < 0.002:
				node = index
		_check(node >= 0 and tram_graph.adjacency[node].size() >= 3, "an end joins its street (%d ways meet there)" % (tram_graph.adjacency[node].size() if node >= 0 else 0))
	var bus_graph: Dictionary = TransitStreets.graph(region, city_id, TransitNetwork.BUS)
	_check(bus_graph.edges.all(func(edge: Dictionary) -> bool: return String(edge["class"]) != Roads.TRANSITWAY), "buses don't run on a tramway")

	# Stops on it are platforms beside its track; a line between them keeps to it.
	var length: float = Transitways.length_km(points)
	# In the middle of its two longest pieces, clear of the crossings.
	on_way.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a.length) > float(b.length))
	var places: Array = [TransitStreets._point_at(on_way[0].path, float(on_way[0].length) * 0.5), TransitStreets._point_at(on_way[mini(1, on_way.size() - 1)].path, float(on_way[mini(1, on_way.size() - 1)].length) * 0.5)]
	places.sort_custom(func(a: Vector2, b: Vector2) -> bool: return _station(points, a) < _station(points, b))
	var between: float = _station(points, places[1]) - _station(points, places[0])
	var first: Dictionary = TransitNetwork.snap_stop(region, places[0], city_id, TransitNetwork.TRAM)
	var last: Dictionary = TransitNetwork.snap_stop(region, places[1], city_id, TransitNetwork.TRAM)
	_check(String(first.get("road_class", "")) == Roads.TRANSITWAY and String(last.get("road_class", "")) == Roads.TRANSITWAY, "a stop clicked on it goes on it")
	var stop_a: Dictionary = TransitNetwork.add_stop(region, TransitNetwork.TRAM, first)
	var stop_b: Dictionary = TransitNetwork.add_stop(region, TransitNetwork.TRAM, last)
	var site: Dictionary = StopSites.site(stop_a, 1, int(stop_a.side))
	_check(String(site.kind) == StopSites.SIDE and not StopSites.platform(site).is_empty(), "its stop is a side platform")
	var line_plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.TRAM, [stop_a.point, stop_b.point], false, 10.0, [], [int(stop_a.id), int(stop_b.id)])
	_check(line_plan.ok, "a tram line between them is planned (%s)" % line_plan.get("reason", ""))
	if not line_plan.ok:
		quit(1)
		return
	var line: Dictionary = TransitNetwork.add_line(region, line_plan.line, 0)
	_check(absf(float(line.length_km) - between) < 0.03, "the line keeps to the right of way (%.0f m for %.0f m between the stops)" % [line.length_km * 1000.0, between * 1000.0])
	_check(float(line.track_km) < 0.01, "a tram on its tramway lays no new track (%.0f m)" % (float(line.track_km) * 1000.0))

	# Lanes: its pieces join the streets; at a crossing the street gives way
	# or there are lights; cars are never sent down it.
	var reach := Rect2(region.cities[city_id].center_km, Vector2.ZERO).grow(4.0)
	var lanes = Lanes.build(Lanes.collect(region, city_id, reach), region.cities[city_id].center_km, Junctions.busy_cells(region, region.cities[city_id]["neighborhood_ids"]))
	var own: Array = []
	for way in range(lanes.way_from.size()):
		if lanes.way_class[way] == Roads.TRANSITWAY:
			own.append(way)
	_check(own.size() == on_way.size() * 2, "each piece is a way each direction in the lanes (%d)" % own.size())
	var crossing_seen := false
	for way in own:
		var node: int = lanes.way_to[way]
		var classes: Array = lanes.node_arms[node].map(func(arm: Dictionary) -> String: return arm.class)
		if classes.count(Roads.TRANSITWAY) >= 2:
			crossing_seen = true
			_check(lanes.node_control[node] in [Junctions.SIGNALS, Junctions.STOP], "a crossing is lit or the street stops (%s)" % lanes.node_control[node])
			if lanes.node_control[node] == Junctions.STOP:
				_check(lanes.way_control[way] == Lanes.FREE, "a tram goes first over a crossing with a stop sign")
	_check(crossing_seen == (crossings > 0), "its crossings are junctions")
	var runs: Array = Routes.runs(line, region.cities[city_id].center_km)
	_check(runs.all(func(run: Dictionary) -> bool: return not Routes.follow(lanes, run).is_empty()), "trams can follow the line in the lanes")

	# The timetable: driving on it is not slowed by traffic.
	var times: Dictionary = Times.of(region, line)
	_check(not times.is_empty() and times.matched, "the line is timed along its lanes")
	_check(float(times.drive) < 0.05, "no minute of it is street driving that traffic slows (%.2f min)" % float(times.get("drive", -1.0)))

	# It can't be removed while the line runs on it, nor its stops.
	var refused: Dictionary = Transitways.remove(region, int(result.way.id))
	_check(not refused.ok and line.name in String(refused.reason), "it stays while a line runs on it (%s)" % refused.reason)
	TransitNetwork.remove_line(region, int(line.id))
	_check(not Transitways.remove(region, int(result.way.id)).ok, "or a stop is on it")
	TransitNetwork.remove_stop(region, int(stop_a.id))
	TransitNetwork.remove_stop(region, int(stop_b.id))
	var removed: Dictionary = Transitways.remove(region, int(result.way.id))
	_check(removed.ok and region.transitways.is_empty() and not RoadLand.contains_reserved(region, middle), "then it is removed and its land freed (%s)" % removed.reason)
	_check(TransitStreets.graph(region, city_id, TransitNetwork.TRAM).edges.all(func(edge: Dictionary) -> bool: return String(edge["class"]) != Roads.TRANSITWAY), "the graph forgets it")

	# Not across a highway or water.
	var corner := Transitways.path_for(TransitNetwork.BUS, [Vector2(0, 0), Vector2(0.1, 0), Vector2(0.1, 0.1)])
	_check(corner.size() > 3 and corner[0] == Vector2(0, 0) and corner[-1] == Vector2(0.1, 0.1), "a corner is rounded")
	_check(Transitways.length_km(corner) < 0.2, "the rounded corner cuts it short")
	if failures == 0:
		print("transitways smoke: ok")
	quit(1 if failures > 0 else 0)


## How far along `points` (km) the point nearest `point` is.
static func _station(points: PackedVector2Array, point: Vector2) -> float:
	var best := INF
	var result := 0.0
	var along := 0.0
	for index in range(1, points.size()):
		var closest: Vector2 = Geometry2D.get_closest_point_to_segment(point, points[index - 1], points[index])
		if closest.distance_to(point) < best:
			best = closest.distance_to(point)
			result = along + points[index - 1].distance_to(closest)
		along += points[index - 1].distance_to(points[index])
	return result


func _check(condition: bool, label: String) -> void:
	if not condition:
		failures += 1
		push_error(label)
