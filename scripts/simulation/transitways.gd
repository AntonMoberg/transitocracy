extends RefCounted
## Rights of way for buses or trams alone: a busway or a tramway the player
## draws from a street, across land and other streets, to a street. Its land
## is cleared as a road's is (RoadLand: what stands in the way is demolished,
## its people and jobs paid off, the blocks beside it parcelled again); the
## streets it crosses stay, crossing it at grade (lights at a main road, else
## the street stops for it: JunctionTypes).
##
## It is no road: cars never use it. The transit graph (TransitStreets) and
## the traffic lanes (TrafficLanes) take it in as streets of class TRANSITWAY,
## split where it crosses a street, so lines route over it, stops go on it,
## the timetable and the vehicles drive it, free of the traffic on the
## streets.
##
## Records on RegionData.transitways: {id, mode, points (km), city_id, cost,
## project_id (its land's reservation)}.

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const RoadLand = preload("res://scripts/simulation/road_land.gd")

const BUS := "Bus"
const TRAM := "Tram"
## Building cost per km, besides the land: a busway's paving, a tramway's
## bed and double track.
const KM_COST := {BUS: 3000000.0, TRAM: 10000000.0}
## Running speed on it (km/h): nothing in the way but its crossings.
const SPEED_KMH := {BUS: 50.0, TRAM: 55.0}
## Tightest curve (km) its corners are rounded to.
const RADIUS_KM := {BUS: 0.03, TRAM: 0.035}
const MIN_KM := 0.03
## An end this close to a street (or another right of way) joins it there.
const JOIN_KM := 0.004
## A crossing this close to an end is that end's join, not a crossing.
const END_KM := 0.006
const PROJECT_BASE := -100000 # its land's reservation: PROJECT_BASE - id
const CORNER_STEPS := 8


## The right of way's centre line for the clicked points: corners rounded to
## the mode's radius (or less where the legs are short).
static func path_for(mode: String, clicks: Array) -> PackedVector2Array:
	var result := PackedVector2Array()
	if clicks.size() < 2:
		for point in clicks:
			result.append(point)
		return result
	result.append(clicks[0])
	for index in range(1, clicks.size() - 1):
		var before: Vector2 = clicks[index - 1]
		var corner: Vector2 = clicks[index]
		var after: Vector2 = clicks[index + 1]
		var a: Vector2 = (before - corner).normalized()
		var b: Vector2 = (after - corner).normalized()
		# The angle between the legs at the corner: PI where it runs straight on.
		var between: float = acos(clampf(a.dot(b), -1.0, 1.0))
		if between > PI - 0.02 or between < 0.05:
			result.append(corner)
			continue
		var half: float = between * 0.5
		# The arc meets each leg `cut` from the corner.
		var radius: float = float(RADIUS_KM.get(mode, 0.03))
		var cut: float = radius / tan(half)
		var room: float = minf(corner.distance_to(before), corner.distance_to(after)) * 0.5
		if cut > room:
			cut = room
			radius = cut * tan(half)
		var start: Vector2 = corner + a * cut
		var finish: Vector2 = corner + b * cut
		var center: Vector2 = corner + (a + b).normalized() * (radius / sin(half))
		var from_angle: float = (start - center).angle()
		var sweep: float = wrapf((finish - center).angle() - from_angle, -PI, PI)
		for step in range(CORNER_STEPS + 1):
			result.append(center + Vector2.from_angle(from_angle + sweep * float(step) / float(CORNER_STEPS)) * radius)
	result.append(clicks[-1])
	return result


static func length_km(points: PackedVector2Array) -> float:
	var total := 0.0
	for index in range(1, points.size()):
		total += points[index - 1].distance_to(points[index])
	return total


## Where streets of `street_paths` cross the path: stations (km along it),
## the ends' own joins left out.
static func crossings(points: PackedVector2Array, street_paths: Array) -> PackedFloat32Array:
	var total: float = length_km(points)
	var result: Array = []
	for street in street_paths:
		var path: PackedVector2Array = street
		var bounds := Rect2(path[0], Vector2.ZERO)
		for point in path:
			bounds = bounds.expand(point)
		var along := 0.0
		for index in range(1, points.size()):
			var a: Vector2 = points[index - 1]
			var b: Vector2 = points[index]
			if bounds.grow(0.001).intersects(Rect2(a, Vector2.ZERO).expand(b)):
				for at in range(1, path.size()):
					var hit = Geometry2D.segment_intersects_segment(a, b, path[at - 1], path[at])
					if hit != null:
						var station: float = along + a.distance_to(hit)
						if station > END_KM and station < total - END_KM:
							result.append(station)
			along += a.distance_to(b)
	result.sort()
	var kept := PackedFloat32Array()
	for station in result:
		if kept.is_empty() or station - kept[-1] > 0.002:
			kept.append(station)
	return kept


## The path cut where streets cross it: each piece ends on a street (or at
## the right of way's own ends), so streets and pieces meet there.
static func split(points: PackedVector2Array, street_paths: Array) -> Array:
	var cuts: PackedFloat32Array = crossings(points, street_paths)
	var pieces: Array = []
	var piece := PackedVector2Array([points[0]])
	var along := 0.0
	var next := 0
	for index in range(1, points.size()):
		var a: Vector2 = points[index - 1]
		var b: Vector2 = points[index]
		var step: float = a.distance_to(b)
		while next < cuts.size() and cuts[next] <= along + step:
			var at: Vector2 = a.lerp(b, (cuts[next] - along) / maxf(step, 0.000001))
			piece.append(at)
			pieces.append(piece)
			piece = PackedVector2Array([at])
			next += 1
		piece.append(b)
		along += step
	pieces.append(piece)
	return pieces.filter(func(one: PackedVector2Array) -> bool: return length_km(one) > 0.001)


## The streets of a city (not highways), as paths: what a right of way
## crosses and joins.
static func street_paths(region, city_id: int) -> Array:
	var result: Array = []
	for link in region.road_links:
		if link.road_class == Roads.HIGHWAY or link.points.size() < 2:
			continue
		var cities: Array = [region.road_nodes[link.from_node_id].city_id, region.road_nodes[link.to_node_id].city_id, link.border_city_ids.x, link.border_city_ids.y]
		if cities.has(city_id):
			result.append(link.points)
	for neighborhood_id in region.cities[city_id]["neighborhood_ids"]:
		var neighborhood = region.neighborhoods[neighborhood_id]
		var layout = neighborhood.street_layout
		if layout == null or neighborhood.development_plan == null:
			continue
		for edge_id in range(layout.edges.size()):
			if layout.phases[edge_id] > neighborhood.development_plan.completed_phase or layout.closed_edges.has(edge_id):
				continue
			if layout.edge_paths.has(edge_id):
				result.append(layout.edge_paths[edge_id])
			else:
				var edge: Vector2 = layout.edges[edge_id]
				result.append(PackedVector2Array([layout.nodes[int(edge.x)], layout.nodes[int(edge.y)]]))
	return result


## The rights of way of a city, cut at the streets that cross them:
## [{id, mode, path}].
static func pieces(region, city_id: int, streets: Array = []) -> Array:
	var result: Array = []
	var crossing: Array = []
	for way in region.transitways:
		if int(way.city_id) != city_id:
			continue
		if crossing.is_empty():
			crossing = streets if not streets.is_empty() else street_paths(region, city_id)
		for piece in split(way.points, crossing):
			result.append({"id": int(way.id), "mode": String(way.mode), "path": piece})
	return result


## Changes whenever a right of way is built or removed.
static func revision(region) -> int:
	var parts: Array = []
	for way in region.transitways:
		parts.append([int(way.id), way.points.size()])
	return hash(parts)


static func find(region, way_id: int) -> Dictionary:
	for way in region.transitways:
		if int(way.id) == way_id:
			return way
	return {}


## The right of way whose centre line passes within `reach_km` of a point, or
## -1.
static func near(region, point: Vector2, reach_km: float) -> int:
	var best := -1
	var best_distance: float = reach_km
	for way in region.transitways:
		for index in range(1, way.points.size()):
			var distance: float = Geometry2D.get_closest_point_to_segment(point, way.points[index - 1], way.points[index]).distance_to(point)
			if distance < best_distance:
				best_distance = distance
				best = int(way.id)
	return best


## Whether a path (a line's) runs along the right of way for some way.
static func carries(way: Dictionary, path: PackedVector2Array) -> bool:
	var points: PackedVector2Array = way.points
	var hits := 0
	for point in path:
		for index in range(1, points.size()):
			if Geometry2D.get_closest_point_to_segment(point, points[index - 1], points[index]).distance_to(point) < 0.004:
				hits += 1
				break
		if hits >= 3:
			return true
	return false


## What building it would take: {ok, reason, km, crossings, build_cost,
## land (RoadLand.preview), cost (all of it), homes, jobs}.
static func preview(region, mode: String, points: PackedVector2Array, city_id: int) -> Dictionary:
	var km: float = length_km(points)
	if points.size() < 2 or km < MIN_KM:
		return {"ok": false, "reason": "A right of way runs at least %d m." % roundi(MIN_KM * 1000.0)}
	for link in region.road_links:
		if link.road_class != Roads.HIGHWAY:
			continue
		for index in range(1, link.points.size()):
			for at in range(1, points.size()):
				if Geometry2D.segment_intersects_segment(link.points[index - 1], link.points[index], points[at - 1], points[at]) != null:
					return {"ok": false, "reason": "A right of way can't cross a highway."}
	if region.terrain != null:
		var along := 0.0
		while along < km:
			if region.terrain.water_at(_point_at(points, along)):
				return {"ok": false, "reason": "A right of way can't cross water."}
			along += 0.01
	var land: Dictionary = RoadLand.preview(region, points, Roads.TRANSITWAY)
	var build: float = km * float(KM_COST[mode])
	var homes := 0
	var jobs := 0
	for item in land.get("neighborhoods", []):
		homes += int(item.homes)
		jobs += int(item.jobs)
	return {"ok": true, "reason": "", "km": km, "crossings": crossings(points, street_paths(region, city_id)).size(), "build_cost": build, "land": land, "cost": build + float(land.cost), "homes": homes, "jobs": jobs}


## Build it (RoadRebuild.edit, on a copy of the region): clear its land, pay
## for it and open it. {ok, reason, way}.
static func build(region, mode: String, points: PackedVector2Array, city_id: int, day_key: int) -> Dictionary:
	var plan: Dictionary = preview(region, mode, points, city_id)
	if not plan.ok:
		return plan
	var treasury_owner = region.jurisdictions[region.city_jurisdiction_ids[city_id]]
	if not region.dev_mode and treasury_owner.treasury < float(plan.cost):
		return {"ok": false, "reason": "Not enough money: it costs $%d." % roundi(plan.cost)}
	var way_id: int = region.next_transitway_id
	region.next_transitway_id += 1
	var project_id: int = PROJECT_BASE - way_id
	RoadLand.apply(region, points, Roads.TRANSITWAY, project_id, plan.land)
	RoadLand.rebuild_cleared(region, points, Roads.TRANSITWAY, plan.land, day_key)
	if not region.dev_mode:
		treasury_owner.treasury -= float(plan.cost)
	var way := {"id": way_id, "mode": mode, "points": points, "city_id": city_id, "cost": float(plan.cost), "project_id": project_id}
	region.transitways.append(way)
	region.road_geometry_revision += 1
	region.transit_revision += 1
	return {"ok": true, "reason": "", "way": way, "homes": plan.homes, "jobs": plan.jobs, "cost": plan.cost, "km": plan.km}


## Lines that run along it: it can't go while they do.
static func lines_on(region, way: Dictionary) -> Array:
	return region.transit_lines.filter(func(line: Dictionary) -> bool: return String(line.mode) == String(way.mode) and line.has("path_points") and carries(way, line.path_points))


## Remove it (RoadRebuild.edit): its land is freed to be built on again; no
## refund. {ok, reason}.
static func remove(region, way_id: int) -> Dictionary:
	var way: Dictionary = find(region, way_id)
	if way.is_empty():
		return {"ok": false, "reason": "That right of way is gone."}
	var using: Array = lines_on(region, way)
	if not using.is_empty():
		return {"ok": false, "reason": "%s runs on it: remove or reroute the line first." % using[0].name}
	for stop in region.transit_stops:
		if String(stop.get("road_class", "")) == Roads.TRANSITWAY and near(region, stop.point, 0.002) == way_id:
			return {"ok": false, "reason": "Stop %s is on it: remove the stop first." % stop.name}
	region.transitways.erase(way)
	RoadLand.release_project(region, int(way.project_id))
	region.road_geometry_revision += 1
	region.transit_revision += 1
	return {"ok": true, "reason": ""}


## The part of a path between two stations (km).
static func slice(points: PackedVector2Array, from_km: float, to_km: float) -> PackedVector2Array:
	var result := PackedVector2Array([_point_at(points, from_km)])
	var along := 0.0
	for index in range(1, points.size()):
		along += points[index - 1].distance_to(points[index])
		if along > from_km and along < to_km:
			result.append(points[index])
	result.append(_point_at(points, to_km))
	return result


static func _point_at(points: PackedVector2Array, km: float) -> Vector2:
	var along := 0.0
	for index in range(1, points.size()):
		var step: float = points[index - 1].distance_to(points[index])
		if along + step >= km:
			return points[index - 1].lerp(points[index], (km - along) / maxf(step, 0.000001))
		along += step
	return points[-1]
