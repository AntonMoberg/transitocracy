extends SceneTree
## Bus and tram stops take their place in the street (StopSites): a bulb
## across the parking lane, a tram island beside the inner lane with the
## lanes outside it swung out, or a kerbside stop; parking gives way to them,
## and a stop clicked too near a junction slides to where its platform fits.
## A bus stop placed beside a tram island goes onto it: buses share the
## island, halting in the tram's lane.

const TestWorld = preload("res://tests/test_world.gd")
const LineSmoke = preload("res://tests/transit_line_smoke.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const TransitTool = preload("res://scripts/game/transit_tool.gd")
const StopSites = preload("res://scripts/simulation/stop_sites.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const TrafficLanes = preload("res://scripts/simulation/traffic_lanes.gd")
const ParkedCars = preload("res://scripts/ui/parked_cars.gd")
const TrafficLayer = preload("res://scripts/ui/traffic_layer.gd")
const CityView3D = preload("res://scripts/ui/city_view_3d.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	# Which kind of site each street gets.
	_check(StopSites.kind_for("Bus", "Local", 1) == StopSites.BULB, "a bus stop on a street with parking is a bulb")
	_check(StopSites.kind_for("Tram", "Arterial", 1) == StopSites.BULB, "a tram stop on a one-lane street is a bulb")
	_check(StopSites.kind_for("Tram", "Arterial", 2) == StopSites.ISLAND, "a tram stop on a two-lane street is an island")
	_check(StopSites.kind_for("Tram", "Collector", 2) == StopSites.KERB, "on a two-lane collector without parking it stops at the kerb: a stop never widens the street")
	_check(TransitNetwork.tram_kerb_lane("Collector", 2) and not TransitNetwork.tram_kerb_lane("Arterial", 2) and not TransitNetwork.tram_kerb_lane("Collector", 1), "trams run in the kerb lane only where two lanes each way leave no parking")
	_check(StopSites.kind_for("Bus", "Collector", 2) == StopSites.KERB, "a bus on a street without parking stops at the kerb")

	var built: Dictionary = TestWorld.build(1729)
	var region = built.region
	var city_id: int = region.start_city_id
	# Along a collector widened to two lanes, a tram's track moves out to
	# the kerb lane, and back in on the streets either side.
	var collector = null
	for link in region.road_links:
		if link.road_class == "Collector" and link.points.size() >= 2 and _length_km(link.points) > 0.15:
			collector = link
			break
	if collector != null:
		var before_lanes: int = collector.lanes_per_direction
		collector.lanes_per_direction = 2
		var run: PackedVector2Array = collector.points
		var dir: Vector2 = (run[1] - run[0]).normalized()
		var approach := PackedVector2Array([run[0] - dir.orthogonal() * 0.1, run[0]])
		approach.append_array(run.slice(1))
		var dense: PackedVector2Array = TransitNetwork.tram_lane_points(region, approach)
		var spread: PackedFloat32Array = TransitNetwork.tram_spread(region, dense)
		var outer: float = (TransitNetwork.TRAM_TRACK_KM + Section.lane_m(collector.road_class) * 0.001) / TransitNetwork.TRAM_TRACK_KM
		_check(absf(spread[dense.size() / 2 + 1] - outer) < 0.01 or absf(spread[-2] - outer) < 0.01, "along the widened collector the track lies in the kerb lane")
		_check(absf(spread[0] - 1.0) < 0.001, "on the street before it, in the inner lane")
		collector.lanes_per_direction = before_lanes
	var points: Array = LineSmoke.stop_points_across(region, city_id, 5, TransitNetwork.TRAM)
	_check(points.size() >= 3, "tram stops fit along the town's main streets (%d)" % points.size())
	var ids: Array = []
	for point in points:
		var stop: Dictionary = TransitNetwork.add_stop(region, TransitNetwork.TRAM, TransitNetwork.snap_stop(region, point, city_id, TransitNetwork.TRAM))
		ids.append(int(stop.id))
	var plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.TRAM, points, false, 6.0, [], ids)
	_check(plan.ok, "a tram line connects them")
	if plan.ok:
		TransitNetwork.add_line(region, plan.line, 0)
	var sites: Array = StopSites.for_city(region, city_id)
	_check(sites.size() == ids.size() * 2, "a line running both ways stops on both sides (%d sites)" % sites.size())
	for site in sites:
		var platform: PackedVector2Array = StopSites.platform(site)
		_check(platform.size() >= 5, "each site has its platform")
		var lanes: int = StopSites.lanes_at(region, site.point, site.road_class)
		_check(String(site.kind) == StopSites.kind_for("Tram", site.road_class, lanes), "a site's kind follows its street")
		# The platform's edge meets the vehicle's lane and stays off the rails.
		var nearest := INF
		for corner in platform:
			nearest = minf(nearest, absf((corner - site.point).dot(site.right)) * 1000.0)
		_check(nearest >= 2.9, "the platform stays clear of the tram's body (%.1f m from the centre)" % nearest)

	# An island swings the lanes outside it; the tram's lane runs straight.
	var island: Dictionary = {}
	for site in sites:
		if String(site.kind) == StopSites.ISLAND:
			island = site
			break
	if island.is_empty():
		# This seed's tram street has one lane each way: widen it.
		for link in region.road_links:
			if link.road_class != "Highway":
				link.lanes_per_direction = 2
		sites = StopSites.for_city(region, city_id)
		for site in sites:
			if String(site.kind) == StopSites.ISLAND:
				island = site
				break
	_check(not island.is_empty(), "a tram stop on a two-lane street is an island")
	if not island.is_empty():
		var origin: Vector2 = region.cities[city_id].center_km
		var lanes = TrafficLanes.build(TrafficLanes.collect(region, city_id, region.cities[city_id].frame_km.grow(0.5)), origin)
		var at: Vector2 = (Vector2(island.point) - origin) * 1000.0
		var inner := INF
		var outer := INF
		var away := INF
		for way in range(lanes.way_tracks.size()):
			var tracks: Array = lanes.way_tracks[way]
			if tracks.size() < 2 or tracks[0].points.size() < 2:
				continue
			var heading: Vector2 = (tracks[0].points[-1] - tracks[0].points[0]).normalized()
			if heading.dot(island.along) < 0.9:
				continue
			var near_inner: float = _distance(tracks[0].points, at)
			if near_inner > 6.0:
				continue
			inner = near_inner
			outer = _distance(tracks[1].points, at)
			# Further along, beyond the taper, the lane is back in place.
			var later: Vector2 = at + Vector2(island.along) * (float(island.half_m) + StopSites.NOSE_M + StopSites.LANE_TAPER_M + 8.0)
			if _distance(tracks[0].points, later) < 6.0:
				away = _distance(tracks[1].points, later) - _distance(tracks[0].points, later)
		var swung: float = outer - inner
		print("Island lanes: inner %.2f m, next %.2f m off the stop; past it %.2f m apart" % [inner, outer, away])
		_check(absf(swung - (Section.LANE_M + StopSites.ISLAND_M)) < 0.6, "beside the island the next lane is a lane and an island out (%.2f m)" % swung)
		_check(away == INF or absf(away - Section.LANE_M) < 0.6, "past the island it is back beside the inner lane (%.2f m)" % away)

		# A bus stop clicked a little along the island's side shares it.
		var jogs_before: int = StopSites.lane_jogs(region, city_id).size()
		# (Clicked by the tram stop: the island stands against a junction.)
		var tram_stop: Dictionary = TransitNetwork.find_stop(region, int(island.stop_id))
		var by_stop: Dictionary = island.duplicate()
		by_stop.point = tram_stop.point
		var click: Vector2 = StopSites.at(by_stop, 10.0, float(island.kerb_m) - 1.0)
		var snapped: Dictionary = TransitNetwork.snap_stop(region, click, city_id, TransitNetwork.BUS)
		var fitted: Dictionary = TransitTool.line_up(region, TransitNetwork.BUS, snapped)
		_check(not fitted.is_empty() and fitted.point.distance_to(tram_stop.point) < 0.0005, "a bus stop clicked beside a tram island goes onto its stop")
		_check(island.has("junction") and absf(float(island.shift_m)) > 0.0, "the island stands against a junction")
		if not fitted.is_empty():
			var bus_stop: Dictionary = TransitNetwork.add_stop(region, TransitNetwork.BUS, fitted)
			var shared: Dictionary = {}
			for site in StopSites.for_city(region, city_id):
				if int(site.stop_id) == int(bus_stop.id):
					shared = site
			_check(shared.get("shared", -1) == int(island.stop_id) and String(shared.get("kind", "")) == StopSites.ISLAND, "the bus stop's site is the tram's island")
			_check(StopSites.kerb_zone(shared).is_empty() and StopSites.lane_jog(shared).is_empty(), "it builds nothing of its own")
			_check(StopSites.lane_jogs(region, city_id).size() == jogs_before, "the lanes swing once round the shared island")
			_check(StopSites.shared_islands(region, city_id).size() == 1, "buses halt at one shared island")
			# A bus line through it keeps to the tram's lane on that street.
			var ahead: Dictionary = TransitNetwork.snap_stop(region, StopSites.at(island, 160.0, float(island.kerb_m) - 1.0), city_id, TransitNetwork.BUS)
			if not ahead.is_empty():
				var other: Dictionary = TransitNetwork.add_stop(region, TransitNetwork.BUS, ahead)
				var bus_plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.BUS, [bus_stop.point, other.point], false, 10.0, [], [int(bus_stop.id), int(other.id)])
				_check(bus_plan.ok, "a bus line runs from the shared island")
				if bus_plan.ok:
					var line: Dictionary = TransitNetwork.add_line(region, bus_plan.line, 0)
					var traffic = TrafficLayer.new()
					traffic.set_lanes(lanes)
					var fleet = traffic.fleet
					fleet.islands = StopSites.shared_islands(region, city_id).map(func(entry: Array) -> Array: return [(entry[0] - origin) * 1000.0, entry[1]])
					var found: Dictionary = StopSites.halts(region, city_id)
					for stop_id in found:
						fleet.halts[stop_id] = found[stop_id].map(func(entry: Array) -> Array: return [(entry[0] - origin) * 1000.0, entry[1]])
					var fleet_plan = fleet.make_plan(line, origin)
					# Both ways: the stop is served on both sides, each an island.
					var lanes_used: Array = []
					if fleet_plan != null:
						for step in fleet_plan.steps:
							for stop_s in step.stops:
								if _near_place(step.track.points, stop_s, at):
									lanes_used.append(step.track.lane)
					_check(not lanes_used.is_empty() and lanes_used.all(func(lane: int) -> bool: return lane == 0), "the bus halts at the island in the tram's lane, both ways (lanes %s)" % [lanes_used])
					traffic.free()

	# A drive or lot entrance where a bulb would go: placing slides the stop
	# clear of it where it can, else it is a street stop: nothing built, the
	# parking cleared along it.
	var drives: Array = StopSites.entrances(region, city_id)
	_check(not drives.is_empty(), "the town's drives and lot entrances are known (%d)" % drives.size())
	var tried_drives := 0
	var street_seen := false
	var slid_seen := false
	for entrance in drives:
		if tried_drives >= 40:
			break
		# Clicked just in front of the drive's mouth, on its side.
		var click: Vector2 = Vector2(entrance[0]) + Vector2(entrance[1]) * 0.004
		var in_front: Dictionary = TransitNetwork.snap_stop(region, click, city_id, TransitNetwork.BUS)
		if in_front.is_empty() or not TransitTool.platform_fit(region, TransitNetwork.BUS, in_front).is_empty():
			continue
		if not StopSites.street_stop(region, TransitNetwork.BUS, in_front):
			continue
		tried_drives += 1
		var placed_at: Dictionary = TransitTool.fit_stop(region, TransitNetwork.BUS, in_front)
		_check(not placed_at.is_empty(), "a stop in front of a drive is placed")
		if placed_at.is_empty():
			continue
		if placed_at.point.distance_to(in_front.point) > 0.0005:
			slid_seen = true
			_check(not StopSites.street_stop(region, TransitNetwork.BUS, placed_at) and placed_at.point.distance_to(in_front.point) <= (TransitTool.SLIDE_M + 3.0) * 0.001, "it slides along the street clear of the drive")
		elif not street_seen:
			street_seen = true
			var street_stop: Dictionary = TransitNetwork.add_stop(region, TransitNetwork.BUS, placed_at)
			var street_site: Dictionary = {}
			for one in StopSites.for_city(region, city_id):
				if int(one.stop_id) == int(street_stop.id):
					street_site = one
			_check(String(street_site.get("kind", "")) == StopSites.STREET, "with no clear spot near, it is a street stop")
			_check(StopSites.platform(street_site).is_empty() and not StopSites.kerb_zone(street_site).is_empty(), "a street stop builds nothing and clears the parking along it")
			TransitNetwork.remove_stop(region, int(street_stop.id))
		_check(TransitTool.fit_stop(region, TransitNetwork.BUS, in_front, false).point == in_front.point, "Shift keeps it in front of the drive")
	_check(tried_drives > 0, "some click lands in front of a drive")
	print("drives tried %d: slid clear %s, street stop %s" % [tried_drives, slid_seen, street_seen])

	# Parking gives way where a bulb or island takes the parking lane.
	var zones: Array = ParkedCars._stops(region, city_id)
	var expected := 0
	for site in StopSites.for_city(region, city_id):
		if float(site.parking_m) > 0.0 and not site.has("shared"):
			expected += 1
			var zone: Array = StopSites.kerb_zone(site)
			var bay: Vector2 = StopSites.at(site, 0.0, float(site.kerb_m) - Section.PARKING_M * 0.5)
			_check(ParkedCars.in_zones([zone], bay), "the bay in front of a platform is kept clear")
			# (Behind it: an island at a junction clears the rest of its block ahead.)
			_check(not ParkedCars.in_zones([zone], StopSites.at(site, -80.0, float(site.kerb_m) - Section.PARKING_M * 0.5)), "bays further along stay")
			if site.has("block_m"):
				_check(ParkedCars.in_zones([zone], StopSites.at(site, float(site.block_m) - 3.0, float(site.kerb_m) - Section.PARKING_M * 0.5)), "an island's block has no parking up to the next junction")
	_check(zones.size() == expected, "every site on a street with parking clears its kerb (%d)" % zones.size())

	# A stop clicked across the street from one of its own, a few metres
	# along, mirrors it: the same place, facing the other way; further along
	# it stays where clicked (stops staggered on purpose).
	var mirrored := 0
	for point in LineSmoke.stop_points_across(region, city_id, 4):
		var first: Dictionary = TransitTool.line_up(region, TransitNetwork.BUS, TransitNetwork.snap_stop(region, point, city_id, TransitNetwork.BUS))
		if first.is_empty():
			continue
		var placed: Dictionary = TransitNetwork.add_stop(region, TransitNetwork.BUS, first)
		var heading := Vector2.from_angle(float(placed.heading))
		var across: Vector2 = -heading.orthogonal() * -float(placed.side) # towards the far side
		var click: Vector2 = placed.point + heading * 0.005 + across * 0.004
		var opposite: Dictionary = TransitNetwork.snap_stop(region, click, city_id, TransitNetwork.BUS)
		if opposite.is_empty() or TransitNetwork.travel_vector(opposite).dot(TransitNetwork.travel_vector(placed)) >= 0.0:
			continue
		var fitted: Dictionary = TransitTool.line_up(region, TransitNetwork.BUS, opposite)
		_check(not fitted.is_empty() and fitted.point.distance_to(placed.point) < 0.0001, "a stop placed across from another mirrors it (%.1f m apart)" % (fitted.point.distance_to(placed.point) * 1000.0 if not fitted.is_empty() else -1.0))
		_check(not fitted.is_empty() and TransitNetwork.travel_vector(fitted).dot(TransitNetwork.travel_vector(placed)) < -0.9, "and serves the other direction")
		var staggered: Dictionary = TransitNetwork.snap_stop(region, placed.point + heading * 0.015 + across * 0.004, city_id, TransitNetwork.BUS)
		# (Where it must slide off a junction or a drive, both slide to the
		# same spot.)
		if not staggered.is_empty() and TransitTool.platform_fit(region, TransitNetwork.BUS, staggered).is_empty() and not StopSites.street_stop(region, TransitNetwork.BUS, staggered):
			var kept: Dictionary = TransitTool.line_up(region, TransitNetwork.BUS, staggered)
			_check(kept.is_empty() or kept.point.distance_to(placed.point) > 0.001, "15 m along it is not pulled opposite (%.1f m)" % (kept.point.distance_to(placed.point) * 1000.0 if not kept.is_empty() else -1.0))
		mirrored += 1
	_check(mirrored > 0, "stops across the street were tried (%d)" % mirrored)

	# Stops go as close as their platforms allow: only one along the same
	# street, the same way, whose platform it would overlap is in the way.
	var town := {"transit_stops": [{"id": 1, "name": "East", "mode": "Bus", "point": Vector2.ZERO, "heading": 0.0, "side": 1}]}
	var at := func(point: Vector2, heading: float, side: int) -> Dictionary: return {"point": point, "heading": heading, "side": side}
	_check(not TransitTool.crowding(town, "Bus", at.call(Vector2(0.015, 0.0), 0.0, 1)).is_empty(), "a bus stop 15 m on along the same way runs into its platform")
	_check(TransitTool.crowding(town, "Bus", at.call(Vector2(0.025, 0.0), 0.0, 1)).is_empty(), "25 m on, the two platforms fit")
	_check(TransitTool.crowding(town, "Bus", at.call(Vector2(0.04, 0.0), 0.0, -1)).is_empty(), "one across the street is not")
	_check(TransitTool.crowding(town, "Bus", at.call(Vector2(0.012, 0.015), PI * 0.5, 1)).is_empty(), "nor one round the corner")
	_check(TransitTool.crowding(town, "Bus", at.call(Vector2(0.03, 0.08), 0.0, 1)).is_empty(), "nor one on the next street over")

	# The painted lane lines swing out round an island as the lanes do: the
	# line on its side moves out by the island's width beside it, eased back
	# over the taper; lines across the street and far off stay put.
	var along := Vector2(1.0, 0.0)
	var jog: Array = [Vector2.ZERO, along, 20.0, StopSites.ISLAND_M, StopSites.LANE_TAPER_M]
	var right := Vector2(-along.y, along.x)
	var lane_line := PackedVector2Array([Vector2(-0.2, 0.0) + right * StopSites.INNER_EDGE_M * 0.001, Vector2(0.2, 0.0) + right * StopSites.INNER_EDGE_M * 0.001])
	var swung: PackedVector2Array = CityView3D.jogged_line(lane_line, [jog])
	var beside := INF
	var far := 0.0
	for point in swung:
		if absf(point.x) < 0.003:
			beside = point.dot(right) * 1000.0
		if absf(point.x) > 0.15:
			far = maxf(far, absf(point.dot(right) * 1000.0 - StopSites.INNER_EDGE_M))
	_check(absf(beside - (StopSites.INNER_EDGE_M + StopSites.ISLAND_M)) < 0.05, "the lane line beside an island moves out by its width (%.2f m)" % beside)
	_check(far < 0.01, "and is back in place past the taper")
	var across_line := PackedVector2Array([lane_line[0] - right * StopSites.INNER_EDGE_M * 0.002, lane_line[1] - right * StopSites.INNER_EDGE_M * 0.002])
	_check(CityView3D.jogged_line(across_line, [jog]) == across_line, "the line across the street stays straight")

	# A stop clicked at a junction slides along its street to where it fits.
	var street_graph: Dictionary = TransitNetwork.Streets.graph(region, city_id, TransitNetwork.Streets.MAIN)
	var tried := 0
	for node_id in range(street_graph.points.size()):
		if street_graph.adjacency[node_id].size() < 3 or tried >= 5:
			continue
		var snapped: Dictionary = TransitNetwork.snap_stop(region, street_graph.points[node_id] + Vector2(0.004, 0.004), city_id, TransitNetwork.BUS)
		if snapped.is_empty() or TransitTool.platform_fit(region, TransitNetwork.BUS, snapped).is_empty():
			continue
		tried += 1
		var fitted: Dictionary = TransitTool.fit_stop(region, TransitNetwork.BUS, snapped)
		if fitted.is_empty():
			continue
		_check(TransitTool.platform_fit(region, TransitNetwork.BUS, fitted).is_empty(), "a slid stop has room for its platform")
		_check(fitted.point.distance_to(snapped.point) <= TransitTool.SLIDE_M * 0.001 + 0.004, "it slides no further than it may")
		_check(TransitNetwork.travel_vector(fitted).dot(TransitNetwork.travel_vector(snapped)) > 0.0, "it keeps to the side clicked")
		# Its platform, ends and all, stops short of the junction's crosswalk.
		var fitted_stop: Dictionary = fitted.duplicate()
		fitted_stop.id = -1
		fitted_stop.mode = TransitNetwork.BUS
		var road: String = String(fitted.road_class)
		var fitted_site: Dictionary = StopSites.site(fitted_stop, StopSites.lanes_at(region, fitted.point, road), int(fitted.side))
		var heading := Vector2.from_angle(float(fitted.heading))
		var node: Vector2 = street_graph.points[node_id]
		var crosswalk_m: float = StopSites._mouth_m(region, TransitNetwork.Streets.graph(region, city_id, TransitNetwork.Streets.ALL), _node_in_all(region, city_id, node), heading) - 1.0
		var nearest_m := INF
		for corner in StopSites.platform(fitted_site):
			nearest_m = minf(nearest_m, absf((corner - node).dot(heading)) * 1000.0)
		_check(nearest_m >= crosswalk_m, "the slid platform ends before the crosswalk (%.1f m from the junction's middle, crosswalk clear at %.1f m)" % [nearest_m, crosswalk_m])
	_check(tried > 0, "stops clicked at junctions are moved off them")
	if failures == 0:
		print("Stop sites smoke checks passed.")
	quit(1 if failures > 0 else 0)


## Whether the place `s` along a lane's points is within 25 m of `at`.
static func _near_place(points: PackedVector2Array, s: float, at: Vector2) -> bool:
	var along := 0.0
	for index in range(1, points.size()):
		var step: float = points[index - 1].distance_to(points[index])
		if along + step >= s:
			return points[index - 1].lerp(points[index], clampf((s - along) / maxf(step, 0.001), 0.0, 1.0)).distance_to(at) < 25.0
		along += step
	return false


static func _length_km(points: PackedVector2Array) -> float:
	var total := 0.0
	for index in range(1, points.size()):
		total += points[index - 1].distance_to(points[index])
	return total


## The node of the city's full street graph at a point (a junction).
static func _node_in_all(region, city_id: int, point: Vector2) -> int:
	var graph: Dictionary = TransitNetwork.Streets.graph(region, city_id, TransitNetwork.Streets.ALL)
	var best := 0
	for node_id in range(graph.points.size()):
		if graph.points[node_id].distance_to(point) < graph.points[best].distance_to(point):
			best = node_id
	return best


static func _distance(points: PackedVector2Array, at: Vector2) -> float:
	var best := INF
	for index in range(1, points.size()):
		best = minf(best, at.distance_to(Geometry2D.get_closest_point_to_segment(at, points[index - 1], points[index])))
	return best


func _check(condition: bool, description: String) -> void:
	if not condition:
		failures += 1
		push_error(description)
