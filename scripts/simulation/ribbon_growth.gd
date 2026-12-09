extends RefCounted
## Ribbon growth (docs/organic_growth_plan.md §3.3, G6): a growing town slowly
## lines the country roads leaving it with single houses, one lot deep. A new
## house goes next to the town's edge or the last house of a ribbon, so ribbons
## creep outward. Houses join the town's nearest district, so they count as
## its homes, and are marked `ribbon` (they belong to no block).

const Geography = preload("res://scripts/simulation/state_geography.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Inventory = preload("res://scripts/simulation/building_inventory.gd")
const Policies = preload("res://scripts/simulation/growth_policies.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")

## A town adds at most one ribbon house this often.
const EVERY_DAYS := 3
## Its growth budget must cover at least this many homes a day.
const MIN_BUDGET := 2.0
## Ribbons start within this distance of the town's built districts...
const START_REACH_KM := 0.25
## ...and continue within this distance of the last house.
const STEP_REACH_KM := 0.06
## A ribbon ends this far from where it left town.
const MAX_LENGTH_KM := 1.6
const FRONTAGE_KM := 0.022
const DEPTH_KM := 0.032
const SETBACK_KM := 0.012
const HOMES := 2
const BUILD_DAYS := 45
## Ribbon lots keep this far (km) from a district's outline.
const DISTRICT_GAP_KM := 0.004


static func advance_day(region, budgets: Dictionary) -> void:
	for city_id in region.inhabited_city_ids:
		if posmod(region.current_day_key + city_id, EVERY_DAYS) != 0 or float(budgets.get(city_id, 0.0)) < MIN_BUDGET:
			continue
		grow(region, city_id)


## Adds one ribbon house to a town if a spot is free. Returns the house or {}.
static func grow(region, city_id: int) -> Dictionary:
	var districts: Array = []
	var houses: Array = []
	for n in region.neighborhoods:
		if n.street_layout == null:
			continue
		if n.city_id == city_id and n.building_model_version > 0 and n.households > 0:
			districts.append(n)
		for b in n.buildings:
			if b.get("ribbon", false):
				houses.append(b)
	if districts.is_empty():
		return {}
	var spot: Dictionary = _best_spot(region, city_id, districts, houses)
	if spot.is_empty():
		return {}
	var home = districts[0]
	for n in districts:
		if n.position_km.distance_to(spot.point) < home.position_km.distance_to(spot.point):
			home = n
	var spec: Dictionary = Inventory.template("Residential", 0, "Garden")
	var house := {"id": "ribbon:%d:%d" % [region.current_day_key, hash(spot.parcel)], "block_id": -1, "ribbon": true, "link_id": spot.link_id, "start_km": spot.start_km,
		"parcel": spot.parcel, "footprints": [spot.footprint], "type": spec.get("type", "House"), "zone": "Residential", "level": 0, "built_day": -1,
		"floors": int(spec.get("floors", 2)), "housing": HOMES, "jobs": 0, "occupied_homes": 0, "occupied_jobs": 0, "phase": 1, "days": BUILD_DAYS,
		"state": "Constructing", "completion_day": region.current_day_key + BUILD_DAYS}
	home.buildings.append(house)
	home.building_geometry_revision += 1
	return house


## The free roadside lot nearest to the town's edge or a ribbon's last house.
static func _best_spot(region, city_id: int, districts: Array, houses: Array) -> Dictionary:
	var edges: Array[Rect2] = []
	for n in districts:
		edges.append(Geography._bounds(n.street_layout.polygon))
	var claimed: Array[Rect2] = []
	var outlines: Array = [] # [bounds, outline] of every district
	for n in region.neighborhoods:
		if n.street_layout != null:
			claimed.append(Geography._bounds(n.street_layout.polygon))
			outlines.append([claimed[-1], n.street_layout.polygon])
	var best: Dictionary = {}
	var best_score := INF
	for link in region.road_links:
		if link.road_class == Roads.HIGHWAY or link.managed_neighborhood_id >= 0 or link.points.size() < 2:
			continue
		var reach: Rect2 = Geography._bounds(link.points).grow(START_REACH_KM)
		if not edges.any(func(edge: Rect2) -> bool: return edge.intersects(reach)):
			continue
		for index in range(1, link.points.size()):
			var a: Vector2 = link.points[index - 1]
			var b: Vector2 = link.points[index]
			var length: float = a.distance_to(b)
			# Lots tile the road one frontage apart, so a ribbon is a row of
			# houses side by side, not houses with gaps between.
			var steps: int = maxi(1, floori(length / FRONTAGE_KM))
			for step in range(steps):
				var along: float = (float(step) + 0.5) * FRONTAGE_KM / length
				var point: Vector2 = a.lerp(b, along)
				if claimed.any(func(box: Rect2) -> bool: return box.has_point(point)):
					continue
				var score: float = _score(point, link.id, edges, districts, houses)
				if score >= best_score:
					continue
				var direction: Vector2 = (b - a).normalized()
				for side in [1.0, -1.0]:
					var lot: Dictionary = _lot(region, link, point, direction, side)
					if lot.is_empty() or _blocked(region, lot.parcel, houses) or _on_district(lot.parcel, outlines):
						continue
					best = lot
					best["link_id"] = link.id
					best["start_km"] = float(score)
					best_score = score
					break
	return best


## Distance to grow there: from a ribbon's last house (on the same road), or
## from a district's edge for a ribbon's first house. INF where out of reach.
static func _score(point: Vector2, link_id: int, edges: Array[Rect2], districts: Array, houses: Array) -> float:
	var best := INF
	for house in houses:
		if int(house.get("link_id", -1)) != link_id:
			continue
		var distance: float = point.distance_to(Geography._bounds(house.parcel).get_center())
		if distance <= STEP_REACH_KM and float(house.get("start_km", 0.0)) + distance <= MAX_LENGTH_KM:
			best = minf(best, float(house.get("start_km", 0.0)) + distance)
	for index in range(edges.size()):
		var edge: Rect2 = edges[index]
		var gap: float = (point - point.clamp(edge.position, edge.end)).length()
		if gap <= START_REACH_KM and Geometry2D.is_point_in_polygon(point, districts[index].street_layout.polygon) == false:
			best = minf(best, gap)
	return best


static func _lot(region, link, point: Vector2, direction: Vector2, side: float) -> Dictionary:
	var normal: Vector2 = direction.orthogonal() * side
	var half_road: float = 0.0005 * (Section.carriageway(link.road_class, link.lanes_per_direction) + 2.0 * Section.sidewalk(link.road_class))
	var near: Vector2 = point + normal * (half_road + SETBACK_KM * 0.3)
	var half := direction * (FRONTAGE_KM * 0.5)
	var deep := normal * DEPTH_KM
	var parcel := PackedVector2Array([near - half, near + half, near + half + deep, near - half + deep])
	if region.terrain != null:
		for corner in parcel:
			if region.terrain.water_at(corner) or region.terrain.slope_at(corner) > 0.15:
				return {}
	if Policies.has_flag(Policies.at(region, point), "no_growth"):
		return {}
	var front: Vector2 = near + normal * SETBACK_KM
	var width := direction * (FRONTAGE_KM * 0.32)
	var body := normal * (DEPTH_KM * 0.45)
	var footprint := PackedVector2Array([front - width, front + width, front + width + body, front - width + body])
	return {"point": point, "parcel": parcel, "footprint": footprint}


## A lot overlaps a house or a road (other than its own frontage).
static func _blocked(region, parcel: PackedVector2Array, houses: Array) -> bool:
	var box: Rect2 = Geography._bounds(parcel)
	# Neighbours share a side: only a real overlap blocks.
	var inset: PackedVector2Array = parcel
	var shrunk: Array[PackedVector2Array] = Geometry2D.offset_polygon(_local(parcel, parcel[0]), -0.001)
	if not shrunk.is_empty():
		inset = PackedVector2Array()
		for point in shrunk[0]:
			inset.append(point + parcel[0])
	for house in houses:
		if Geography._bounds(house.parcel).grow(0.002).intersects(box) and not Geometry2D.intersect_polygons(inset, house.parcel).is_empty():
			return true
	var inner: Rect2 = box.grow(-0.003)
	for link in region.road_links:
		if not Geography._bounds(link.points).grow(0.01).intersects(box):
			continue
		for index in range(1, link.points.size()):
			var a: Vector2 = link.points[index - 1]
			var b: Vector2 = link.points[index]
			if Geometry2D.segment_intersects_segment(a, b, parcel[1], parcel[3]) != null or Geometry2D.segment_intersects_segment(a, b, parcel[0], parcel[2]) != null:
				return true
			if inner.has_point(a) or inner.has_point(b):
				return true
	return false


static func _local(polygon: PackedVector2Array, anchor: Vector2) -> PackedVector2Array:
	var result := PackedVector2Array()
	for point in polygon:
		result.append(point - anchor)
	return result


## A lot reaches into a district. Districts stop at the road between them, so
## a road point can lie outside every district while a lot beside it lies
## on one district's lots.
static func _on_district(parcel: PackedVector2Array, outlines: Array) -> bool:
	var box: Rect2 = Geography._bounds(parcel).grow(DISTRICT_GAP_KM)
	var anchor: Vector2 = parcel[0]
	var local := PackedVector2Array()
	for point in parcel:
		local.append(point - anchor)
	var grown: Array[PackedVector2Array] = Geometry2D.offset_polygon(local, DISTRICT_GAP_KM)
	for entry in outlines:
		if not (entry[0] as Rect2).intersects(box):
			continue
		var outline := PackedVector2Array()
		for point in entry[1]:
			outline.append(point - anchor)
		for part in grown:
			if not Geometry2D.intersect_polygons(part, outline).is_empty():
				return true
	return false
