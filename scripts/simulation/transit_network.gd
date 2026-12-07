extends RefCounted
## Transit lines the player draws, and the service they give each neighborhood pair.
##
## A line is a Dictionary so region snapshots copy it with duplicate(true):
## {id, mode, name, color, city_id, stop_nodes, stop_points, path_points,
##  stop_offsets_km, length_km, loop, headway_min, fare, opened_day}
## Buses run on the road graph between stops. Riders walk to the nearest stop of a
## line, wait half a headway, ride and walk from the stop nearest their destination.

const RoadGraph = preload("res://scripts/simulation/road_graph.gd")

const BUS = "Bus"
const TRAM = "Tram"
const METRO = "Metro"
## speed_kmh includes dwell time at stops. Costs in dollars.
const MODES = {
	BUS: {"speed_kmh": 18.0, "capacity": 70, "vehicle_hour_cost": 110.0, "stop_cost": 25000.0, "km_cost": 0.0, "service_hours": 18.0},
	TRAM: {"speed_kmh": 22.0, "capacity": 200, "vehicle_hour_cost": 180.0, "stop_cost": 400000.0, "km_cost": 8000000.0, "service_hours": 18.0},
	METRO: {"speed_kmh": 38.0, "capacity": 900, "vehicle_hour_cost": 450.0, "stop_cost": 25000000.0, "km_cost": 60000000.0, "service_hours": 19.0},
}
const LINE_COLORS = ["d64545", "2f7fd1", "e39a1b", "3b9a4f", "8a4fc7", "e0559b", "1f9e9a", "7a5a3a"]
const WALK_KMH = 4.8
const STOP_SNAP_KM = 0.6 # a click must land this close to a road junction
const COVER_KM = 0.8 # neighborhoods within this walk of a stop are served
const MIN_STOP_GAP_KM = 0.2
const DEFAULT_HEADWAY_MIN = 10.0
const DEFAULT_FARE = 2.5


## Snap clicked points to road junctions of one city and route the line between
## them. Returns {"ok": true, "line": {...}} or {"ok": false, "reason": "..."}.
static func plan_line(region, mode: String, points: Array, loop: bool = false, headway_min: float = DEFAULT_HEADWAY_MIN) -> Dictionary:
	if not MODES.has(mode):
		return {"ok": false, "reason": "Unknown transit mode."}
	if points.size() < 2:
		return {"ok": false, "reason": "Place at least two stops."}
	var stop_nodes := PackedInt32Array()
	var city_id := -1
	for point in points:
		var node_id: int = nearest_stop_node(region, point)
		if node_id < 0:
			return {"ok": false, "reason": "Stops must be on a road in a city."}
		var node_city: int = region.road_nodes[node_id].city_id
		if city_id >= 0 and node_city != city_id:
			return {"ok": false, "reason": "A line stays within one city."}
		city_id = node_city
		if not stop_nodes.is_empty() and region.road_nodes[node_id].position_km.distance_to(region.road_nodes[stop_nodes[stop_nodes.size() - 1]].position_km) < MIN_STOP_GAP_KM:
			continue
		stop_nodes.append(node_id)
	if stop_nodes.size() < 2:
		return {"ok": false, "reason": "Place stops farther apart."}
	var legs: Array = []
	var leg_count: int = stop_nodes.size() if loop else stop_nodes.size() - 1
	var costs: PackedVector2Array = RoadGraph.free_flow_costs(region)
	for leg in range(leg_count):
		var from_node: int = stop_nodes[leg]
		var to_node: int = stop_nodes[(leg + 1) % stop_nodes.size()]
		var edges: Array[Vector2i] = RoadGraph.route_from_node(region, costs, from_node, to_node)
		if edges.is_empty() and from_node != to_node:
			return {"ok": false, "reason": "No road connects two of the stops."}
		legs.append(edges)
	var path_points := PackedVector2Array()
	var stop_offsets := PackedFloat32Array()
	var length := 0.0
	path_points.append(region.road_nodes[stop_nodes[0]].position_km)
	stop_offsets.append(0.0)
	for leg in range(legs.size()):
		for edge in legs[leg]:
			var link = region.road_links[edge.x]
			var link_points: PackedVector2Array = link.points
			if edge.y != 0:
				link_points = link_points.duplicate()
				link_points.reverse()
			for index in range(1, link_points.size()):
				length += path_points[path_points.size() - 1].distance_to(link_points[index])
				path_points.append(link_points[index])
		if leg + 1 < stop_nodes.size():
			stop_offsets.append(length)
	var stop_points := PackedVector2Array()
	for node_id in stop_nodes:
		stop_points.append(region.road_nodes[node_id].position_km)
	var line := {
		"id": -1, "mode": mode, "name": "", "color": LINE_COLORS[0], "city_id": city_id,
		"stop_nodes": stop_nodes, "stop_points": stop_points, "path_points": path_points,
		"stop_offsets_km": stop_offsets, "length_km": length, "loop": loop,
		"headway_min": headway_min, "fare": DEFAULT_FARE, "opened_day": -1,
	}
	return {"ok": true, "line": line}


static func nearest_stop_node(region, point: Vector2) -> int:
	var usable: PackedByteArray = stop_node_mask(region)
	var best := -1
	var best_distance: float = STOP_SNAP_KM
	for node in region.road_nodes:
		if node.city_id < 0 or usable[node.id] == 0:
			continue
		var distance: float = node.position_km.distance_to(point)
		if distance < best_distance:
			best_distance = distance
			best = node.id
	return best


## Junctions a stop may use: inside a city and joined to the main road network.
static func stop_node_mask(region) -> PackedByteArray:
	var key: int = hash([region.road_geometry_revision, region.road_nodes.size(), region.road_links.size()])
	if region.has_meta("transit_stop_nodes") and region.get_meta("transit_stop_nodes").key == key:
		return region.get_meta("transit_stop_nodes").mask
	var mask: PackedByteArray = RoadGraph.nodes_connected_to_start(region)
	var neighbors: Array = RoadGraph.adjacency(region)["neighbors"]
	for node in region.road_nodes:
		if node.city_id < 0 or neighbors[node.id].is_empty():
			mask[node.id] = 0
	region.set_meta("transit_stop_nodes", {"key": key, "mask": mask})
	return mask


## Vehicles needed to run the line at its headway (round trip for open lines).
static func vehicles(line: Dictionary) -> int:
	var cycle_km: float = line.length_km * (1.0 if line.loop else 2.0)
	var cycle_min: float = cycle_km / MODES[line.mode].speed_kmh * 60.0 + (0.0 if line.loop else 6.0)
	return maxi(1, ceili(cycle_min / maxf(1.0, line.headway_min)))


static func build_cost(line: Dictionary) -> float:
	var mode: Dictionary = MODES[line.mode]
	return mode.stop_cost * line.stop_nodes.size() + mode.km_cost * line.length_km


static func daily_operating_cost(line: Dictionary) -> float:
	var mode: Dictionary = MODES[line.mode]
	return vehicles(line) * mode.service_hours * mode.vehicle_hour_cost


## Daily seats offered in each direction, for crowding warnings.
static func daily_capacity(line: Dictionary) -> float:
	var mode: Dictionary = MODES[line.mode]
	return mode.capacity * mode.service_hours * 60.0 / maxf(1.0, line.headway_min) * 2.0


## Add a planned line to the region and charge its city. Returns the stored line.
static func add_line(region, line: Dictionary, day_key: int) -> Dictionary:
	var stored: Dictionary = line.duplicate(true)
	stored.id = region.next_transit_line_id
	region.next_transit_line_id += 1
	stored.color = LINE_COLORS[stored.id % LINE_COLORS.size()]
	if String(stored.name).is_empty():
		stored.name = "%s %d" % [stored.mode, stored.id + 1]
	stored.opened_day = day_key
	region.transit_lines.append(stored)
	region.transit_revision += 1
	if not region.dev_mode and stored.city_id >= 0:
		region.jurisdictions[region.city_jurisdiction_ids[stored.city_id]].treasury -= build_cost(stored)
	return stored


static func remove_line(region, line_id: int) -> bool:
	for index in range(region.transit_lines.size()):
		if int(region.transit_lines[index].id) == line_id:
			region.transit_lines.remove_at(index)
			region.transit_revision += 1
			return true
	return false


static func find_line(region, line_id: int) -> Dictionary:
	for line in region.transit_lines:
		if int(line.id) == line_id:
			return line
	return {}


static func set_headway(region, line_id: int, headway_min: float) -> void:
	var line: Dictionary = find_line(region, line_id)
	if not line.is_empty():
		line.headway_min = clampf(headway_min, 2.0, 60.0)
		region.transit_revision += 1


## Set each city's transit fares and operating costs for the day from riders per line.
static func settle_day(region, line_riders: Dictionary) -> void:
	for city_area_id in region.city_jurisdiction_ids:
		var area = region.jurisdictions[city_area_id]
		area.daily_transit_revenue = 0.0
		area.daily_transit_expense = 0.0
	for line in region.transit_lines:
		if int(line.city_id) < 0:
			continue
		var area = region.jurisdictions[region.city_jurisdiction_ids[line.city_id]]
		area.daily_transit_revenue += float(line_riders.get(int(line.id), 0.0)) * float(line.fare)
		area.daily_transit_expense += daily_operating_cost(line)


## Per-neighborhood access to each line, cached on the region until lines change.
static func service(region, lines: Array = []):
	var use_region_lines: bool = lines.is_empty()
	if use_region_lines:
		var cached = region.get_meta("transit_service") if region.has_meta("transit_service") else null
		if cached != null and cached.revision == region.transit_revision and cached.neighborhood_count == region.neighborhoods.size():
			return cached
		lines = region.transit_lines
	var result := Service.new()
	result.build(region, lines)
	if use_region_lines:
		region.set_meta("transit_service", result)
	return result


class Service:
	extends RefCounted
	var revision: int = -1
	var neighborhood_count: int = 0
	var lines: Array = []
	## line index -> {neighborhood id: Vector2(stop index, walk km)}
	var access: Array = []
	## neighborhood id -> Array of line indices serving it
	var lines_at: Dictionary = {}

	func build(region, source_lines: Array) -> void:
		revision = region.transit_revision
		neighborhood_count = region.neighborhoods.size()
		lines = source_lines
		for line_index in range(lines.size()):
			var line: Dictionary = lines[line_index]
			var reach: Dictionary = {}
			var stops: PackedVector2Array = line.stop_points
			var candidates: Array = region.cities[line.city_id]["neighborhood_ids"] if int(line.city_id) >= 0 else range(region.neighborhoods.size())
			for neighborhood_id in candidates:
				var position: Vector2 = region.neighborhoods[neighborhood_id].position_km
				var best_stop := -1
				var best_walk: float = COVER_KM
				for stop_index in range(stops.size()):
					var walk: float = position.distance_to(stops[stop_index])
					if walk <= best_walk:
						best_walk = walk
						best_stop = stop_index
				if best_stop >= 0:
					reach[neighborhood_id] = Vector2(best_stop, best_walk)
					if not lines_at.has(neighborhood_id):
						lines_at[neighborhood_id] = []
					lines_at[neighborhood_id].append(line_index)
			access.append(reach)

	func is_empty() -> bool:
		return lines_at.is_empty()

	## Best door-to-door minutes by a drawn line and which line, or Vector2(INF, -1).
	func best(origin: int, destination: int) -> Vector2:
		if not lines_at.has(origin) or not lines_at.has(destination):
			return Vector2(INF, -1)
		var best_minutes: float = INF
		var best_line := -1
		for line_index in lines_at[origin]:
			var reach: Dictionary = access[line_index]
			if not reach.has(destination):
				continue
			var board: Vector2 = reach[origin]
			var alight: Vector2 = reach[destination]
			if int(board.x) == int(alight.x):
				continue
			var line: Dictionary = lines[line_index]
			var offsets: PackedFloat32Array = line.stop_offsets_km
			var ride: float = absf(offsets[int(alight.x)] - offsets[int(board.x)])
			if line.loop:
				ride = minf(ride, float(line.length_km) - ride)
			var minutes: float = (board.y + alight.y) / WALK_KMH * 60.0 + float(line.headway_min) * 0.5 + ride / float(MODES[line.mode].speed_kmh) * 60.0
			if minutes < best_minutes:
				best_minutes = minutes
				best_line = line_index
		return Vector2(best_minutes, best_line)
