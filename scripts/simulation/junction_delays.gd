extends RefCounted
## Time lost at signs and lights, for the simulation's travel times.
##
## The junctions are the very ones the animated cars drive through (TrafficLanes),
## side streets included, so what the player sees and sets is what trips feel.
## Waits depend on the control and on the traffic one has to let by:
## - the road that goes first never waits; a side road waits for a gap in it,
##   which takes ever longer as it gets busy;
## - at an all-way stop everyone stops, and waits longer the more cars come;
## - at lights one waits for green, however quiet or busy it is.
## So signs suit quiet junctions and lights busy ones.
##
## Main roads feel the traffic of the moment (`now`); routes, and local streets'
## own junctions, go by the traffic usual for the roads that meet (USUAL_FLOW).

const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")

const USUAL_FLOW := {Roads.LOCAL: 30.0, Roads.COLLECTOR: 120.0, Roads.ARTERIAL: 250.0, Roads.HIGHWAY: 0.0} # cars an hour, each way
const CACHE := "junction_delays" # region meta, shared with copies; never edited


## Minutes lost on each link (forward, reverse) in usual traffic.
static func usual(region) -> PackedVector2Array:
	return survey(region).usual


## Minutes lost on each link of a survey with `flows` (cars an hour, forward and
## reverse).
static func now(surveyed: Dictionary, flows: PackedVector2Array) -> PackedVector2Array:
	var result := PackedVector2Array()
	result.resize(surveyed.usual.size())
	if flows.size() != result.size():
		return surveyed.usual
	var rivals: PackedInt32Array = surveyed.rivals
	var places: PackedInt32Array = surveyed.places
	var fixed: PackedFloat32Array = surveyed.fixed
	for index in range(places.size() / 4):
		var at: int = index * 4
		var traffic: float = fixed[index]
		for rival in range(places[at + 2], places[at + 3]):
			traffic += flows[rivals[rival] >> 1][rivals[rival] & 1]
		var value: Vector2 = result[places[at] >> 1]
		value[places[at] & 1] += Lanes.wait_seconds(places[at + 1] >> 1, places[at + 1] & 1, traffic) / 60.0
		result[places[at] >> 1] = value
	return result


## Minutes lost at the ends of a neighborhood's streets, by edge and averaged over
## both directions; empty if none are built.
static func local(region, neighborhood_id: int) -> PackedFloat32Array:
	return survey(region).local.get(neighborhood_id, PackedFloat32Array())


## Seconds lost at the end of a way in usual traffic.
static func usual_seconds(lanes, way: int) -> float:
	var traffic := 0.0
	for rival in lanes.rivals(way):
		traffic += USUAL_FLOW.get(lanes.way_class[rival], 0.0)
	return Lanes.wait_seconds(lanes.way_control[way], lanes.way_phase[way], traffic)


## What the streets are and how built-up around; the player's choices come on top (_key).
static func _streets_key(region) -> int:
	var parts: Array = [region.generation_seed, region.road_geometry_revision, region.road_links.size(), Junctions.busy_cells(region, range(region.neighborhoods.size()))]
	for link in region.road_links:
		parts.append(link.id)
		parts.append(link.lanes_per_direction)
		if link.section != "":
			parts.append(link.section)
		if not link.treatments.is_empty():
			parts.append(link.treatments)
	for neighborhood in region.neighborhoods:
		if neighborhood.street_layout != null and neighborhood.development_plan != null:
			parts.append([neighborhood.id, neighborhood.development_plan.completed_phase, neighborhood.street_layout.edges.size(), neighborhood.street_layout.closed_edges.size()])
			if not neighborhood.street_layout.treatments.is_empty():
				parts.append(neighborhood.street_layout.treatments)
	return hash(parts)


static func _key(region, streets: int) -> int:
	return hash([streets, region.junction_control_revision, region.junction_controls.size()])


## Every junction's waits; kept until streets or controls change.
static func survey(region) -> Dictionary:
	var streets: int = _streets_key(region)
	var key: int = _key(region, streets)
	var cached: Dictionary = region.get_meta(CACHE) if region.has_meta(CACHE) else {}
	if cached.get("key", 0) == key and cached.has("usual"):
		return cached
	var result: Dictionary = _build(region, cached.get("cities", {}), cached.get("streets", 0) == streets)
	result["key"] = key
	result["streets"] = streets
	region.set_meta(CACHE, result)
	return result


## places: four numbers for each end of a link's way with a wait: link * 2 +
## direction, control * 2 + phase, and the range in `rivals` (links it lets by,
## as link * 2 + direction); `fixed` is the usual traffic of its other rivals.
static func _build(region, old_cities: Dictionary, same_streets: bool) -> Dictionary:
	var result := {"places": PackedInt32Array(), "rivals": PackedInt32Array(), "fixed": PackedFloat32Array(), "local": {}, "cities": {}}
	var places := PackedInt32Array()
	var rivals := PackedInt32Array()
	var fixed := PackedFloat32Array()
	var usual_minutes := PackedVector2Array()
	usual_minutes.resize(region.road_links.size())
	var reaches: Dictionary = {}
	for city_id in range(region.cities.size()):
		var box := Rect2(region.cities[city_id].center_km, Vector2.ZERO)
		var built := false
		for id in region.cities[city_id].neighborhood_ids:
			if region.neighborhoods[id].street_layout != null:
				box = box.merge(region.neighborhoods[id].street_layout.bounds)
				built = true
		if built:
			reaches[city_id] = box
	for city_id in reaches:
		var lanes = _lanes(region, city_id, reaches[city_id], old_cities, same_streets, result.cities)
		var origin: Vector2 = region.cities[city_id].center_km
		# A junction near two towns counts in the nearer one only.
		var ours := PackedByteArray()
		for point in lanes.node_points:
			var at: Vector2 = origin + point * 0.001
			var own: float = _distance(reaches[city_id], at)
			var nearest := true
			for other in reaches:
				var distance: float = _distance(reaches[other], at)
				if distance < own or (distance == own and other < city_id):
					nearest = false
			ours.append(1 if nearest else 0)
		for way in range(lanes.way_from.size()):
			var node: int = lanes.way_to[way]
			if lanes.way_control[way] == Lanes.FREE or ours[node] == 0:
				continue
			var source: Array = lanes.sources[lanes.way_source[way]]
			var traffic := 0.0
			var other_traffic := 0.0
			var first: int = rivals.size()
			for rival in lanes.rivals(way):
				var from: Array = lanes.sources[lanes.way_source[rival]]
				var usual_flow: float = USUAL_FLOW.get(lanes.way_class[rival], 0.0)
				traffic += usual_flow
				if from[0] == 0 and source[0] == 0:
					rivals.append(from[1] * 2 + rival % 2)
				else:
					other_traffic += usual_flow
			var minutes: float = Lanes.wait_seconds(lanes.way_control[way], lanes.way_phase[way], traffic) / 60.0
			if source[0] == 0:
				places.append_array(PackedInt32Array([source[1] * 2 + way % 2, lanes.way_control[way] * 2 + lanes.way_phase[way], first, rivals.size()]))
				fixed.append(other_traffic)
				var value: Vector2 = usual_minutes[source[1]]
				value[way % 2] += minutes
				usual_minutes[source[1]] = value
				continue
			if not result.local.has(source[1]):
				var edges := PackedFloat32Array()
				edges.resize(region.neighborhoods[source[1]].street_layout.edges.size())
				result.local[source[1]] = edges
			var local_minutes: PackedFloat32Array = result.local[source[1]]
			local_minutes[source[2]] += minutes * 0.5
			result.local[source[1]] = local_minutes
	result.places = places
	result.rivals = rivals
	result.fixed = fixed
	result["usual"] = usual_minutes
	return result


## The city's streets and their controls. The last survey's serve again where
## nothing was built, under the new choices if those changed.
static func _lanes(region, city_id: int, reach: Rect2, old_cities: Dictionary, same_streets: bool, cities: Dictionary):
	var origin: Vector2 = region.cities[city_id].center_km
	if same_streets and old_cities.has(city_id):
		var last: Array = old_cities[city_id]
		cities[city_id] = last if last[1] == region.junction_controls else [last[0], region.junction_controls, last[2].controlled(region.junction_controls, origin)]
		return cities[city_id][2]
	var streets: Array = Lanes.collect(region, city_id, reach.grow(0.5))
	var ids: Array = region.cities[city_id].neighborhood_ids
	var busy: Dictionary = Junctions.busy_cells(region, ids)
	var parts: Array = [busy]
	for street in streets:
		parts.append([street.key, street.source, street.path, street.lanes, street.stations])
	var key: int = hash(parts)
	var lanes = null
	var old: Array = old_cities.get(city_id, [])
	if not old.is_empty() and old[0] == key:
		lanes = old[2] if old[1] == region.junction_controls else old[2].controlled(region.junction_controls, origin)
	else:
		lanes = Lanes.build(streets, origin, busy, false)
		lanes.apply_choices(region.junction_controls, origin)
	cities[city_id] = [key, region.junction_controls, lanes]
	return lanes


static func _distance(box: Rect2, point: Vector2) -> float:
	return point.distance_to(point.clamp(box.position, box.end))
