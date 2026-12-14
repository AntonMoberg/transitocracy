extends RefCounted
## Filling the gaps between placed districts (docs/organic_growth_plan.md,
## "Placed districts"). Land inside the town's outline (the convex hull of its
## districts) that no district or main road covers is a gap; the player turns
## one into a park, a plaza or a parking lot. A filled gap becomes a small
## district of one block without streets: parks count as municipal parks
## (desirability nearby, land value), plazas and parking are paved.

const Geography = preload("res://scripts/simulation/state_geography.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const StreetNetwork = preload("res://scripts/simulation/street_network.gd")
const StreetLayout = preload("res://scripts/simulation/street_layout.gd")
const RoadLand = preload("res://scripts/simulation/road_land.gd")

const PARK := "Park"
const PLAZA := "Plaza"
const PARKING := "Parking"
const ORDER := [PARK, PLAZA, PARKING]
## Cost per hectare and a short description, per kind.
const KINDS := {
	PARK: {"name": "Park", "cost_per_ha": 40000, "about": "Trees and lawns: homes within 500 m are more desirable."},
	PLAZA: {"name": "Plaza", "cost_per_ha": 90000, "about": "A paved square for markets and gatherings."},
	PARKING: {"name": "Parking lot", "cost_per_ha": 60000, "about": "Paved parking beside shops and workplaces."},
}
## How far around the cursor a gap is looked for: a gap reaching this far is
## open land, not a gap.
const WINDOW_KM := 0.6
const MIN_KM2 := 0.002
const MAX_KM2 := 0.3
## Neighbouring districts rarely meet exactly: seams between them would join
## an enclosed gap to the open land outside, so blockers are grown by this
## much while the gap is cut out (closing openings under 20 m, narrower than
## a street), and the gap is grown back after.
const SEAM_KM := 0.010


## The gap under `point`: {polygon, area_km2} or {reason}.
static func find(region, city_id: int, point: Vector2) -> Dictionary:
	if city_id < 0 or region.city_id_at_point(point) != city_id:
		return {"reason": "Fill gaps inside a town."}
	var hull: PackedVector2Array = _town_hull(region, city_id)
	if hull.size() < 3 or not Geometry2D.is_point_in_polygon(point, hull):
		return {"reason": "Not between districts: place a district here instead."}
	# Work in coordinates around the cursor: the world's are large.
	var window := Rect2(point - Vector2.ONE * WINDOW_KM, Vector2.ONE * WINDOW_KM * 2.0)
	var square := PackedVector2Array([Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)])
	for index in range(square.size()):
		square[index] *= WINDOW_KM
	var pieces: Array = Geometry2D.intersect_polygons(square, _local(hull, point))
	for blocker in _blockers(region, window):
		var local: PackedVector2Array = _local(blocker, point)
		if Geometry2D.is_point_in_polygon(Vector2.ZERO, local):
			return {"reason": "Already built: pick land between districts."}
		var grown: PackedVector2Array = _outer(Geometry2D.offset_polygon(local, SEAM_KM, Geometry2D.JOIN_MITER), local)
		var next: Array = []
		for piece in pieces:
			for part in Geometry2D.clip_polygons(piece, grown):
				# A blocker wholly inside a piece comes back as a hole: keep
				# the outline only (the check below refuses such a gap).
				if Geometry2D.is_polygon_clockwise(part) == Geometry2D.is_polygon_clockwise(piece):
					next.append(part)
		pieces = next
	# The cursor may sit in the seam margin at the gap's edge.
	var chosen := PackedVector2Array()
	for piece in pieces:
		if Geometry2D.is_point_in_polygon(Vector2.ZERO, piece):
			chosen = piece
			break
	if chosen.is_empty():
		for piece in pieces:
			for index in range(piece.size()):
				if Geometry2D.get_closest_point_to_segment(Vector2.ZERO, piece[index], piece[(index + 1) % piece.size()]).length() < SEAM_KM * 2.0:
					chosen = piece
					break
			if not chosen.is_empty():
				break
	if not chosen.is_empty():
		for vertex in chosen:
			if absf(vertex.x) > WINDOW_KM - 0.001 or absf(vertex.y) > WINDOW_KM - 0.001:
				return {"reason": "This open land is too large for a fill: place a district."}
		var piece: PackedVector2Array = _outer(Geometry2D.offset_polygon(chosen, SEAM_KM, Geometry2D.JOIN_MITER), chosen)
		var polygon := PackedVector2Array()
		for vertex in piece:
			polygon.append(vertex + point)
		var area: float = absf(Geography.polygon_area(polygon))
		if area < MIN_KM2:
			return {"reason": "This gap is too small."}
		if area > MAX_KM2:
			return {"reason": "This open land is too large for a fill: place a district."}
		for blocker in _blockers(region, Geography._bounds(polygon)):
			for shared in Geometry2D.intersect_polygons(_local(polygon, point), _local(blocker, point)):
				if absf(Geography.polygon_area(shared)) > 0.0005:
					return {"reason": "The gap surrounds a district."}
		return {"polygon": polygon, "area_km2": area}
	return {"reason": "No gap here."}


## What filling the gap costs.
static func cost(kind: String, area_km2: float) -> int:
	return roundi(float(KINDS[kind].cost_per_ha) * area_km2 * 100.0)


## Fills the gap under `point` with `kind`. The town pays (not in dev mode).
static func apply(region, city_id: int, point: Vector2, kind: String) -> Dictionary:
	if not KINDS.has(kind):
		return {"ok": false, "reason": "Unknown fill."}
	var gap: Dictionary = find(region, city_id, point)
	if not gap.has("polygon"):
		return {"ok": false, "reason": gap.reason}
	var price: int = cost(kind, gap.area_km2)
	var city = region.jurisdictions[region.city_jurisdiction_ids[city_id]]
	if not region.dev_mode and city.treasury < price:
		return {"ok": false, "reason": "The town cannot afford it yet ($%d)." % price}
	var polygon: PackedVector2Array = gap.polygon
	if Geometry2D.is_polygon_clockwise(polygon):
		polygon.reverse()
	var center: Vector2 = Geography._bounds(polygon).get_center()
	var grid: Vector2i = Geography.cell_grid_at_point(region.generation_seed, center)
	var neighborhood = RegionGenerator.append_neighborhood(region, city_id, polygon, grid, false)
	var count: int = 1
	for other in region.neighborhoods:
		if other.city_id == city_id and other.street_layout != null and other.street_layout.interior_style == "Fill" and other.street_layout.blocks[0].get("park_kind", "") == kind:
			count += 1
	neighborhood.name = "%s %s%s" % [region.cities[city_id].name, KINDS[kind].name, "" if count == 1 else " %d" % count]
	region.jurisdictions[neighborhood.jurisdiction_id].name = neighborhood.name
	load("res://scripts/world/town_founding.gd")._add_gateway(region, neighborhood)
	neighborhood.housing_capacity = 0
	neighborhood.job_capacity = 0
	neighborhood.development_jobs_by_skill = neighborhood.jobs_by_skill.duplicate()
	var layout = StreetLayout.new()
	layout.key = "fill:%d" % neighborhood.id
	layout.city_id = city_id
	layout.interior_style = "Fill"
	layout.polygon = polygon
	layout.bounds = Geography._bounds(polygon)
	layout.phase_costs = PackedInt64Array([price])
	layout.phase_upkeep = PackedFloat64Array([float(price) * 0.0002])
	layout.blocks = [{"polygon": polygon, "nodes": [], "phase": 1, "seed": hash(layout.key), "park": true, "park_kind": "Municipal" if kind == PARK else kind, "fill": kind, "fringe": false, "area_ha": gap.area_km2 * 100.0}]
	StreetNetwork.attach(region, neighborhood, layout, true, false)
	neighborhood.initially_developed = true
	neighborhood.development_state = "Developed"
	if not region.dev_mode:
		city.treasury -= price
	region.road_geometry_revision += 1
	return {"ok": true, "city_id": city_id, "neighborhood_id": neighborhood.id, "cost": price, "kind": kind}


## The town's outline: the convex hull of its districts.
static func _town_hull(region, city_id: int) -> PackedVector2Array:
	var points := PackedVector2Array()
	var anchor := Vector2.INF
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id != city_id or neighborhood.street_layout == null:
			continue
		for vertex in neighborhood.street_layout.polygon:
			if anchor == Vector2.INF:
				anchor = vertex
			points.append(vertex - anchor)
	if points.size() < 3:
		return PackedVector2Array()
	var hull: PackedVector2Array = Geometry2D.convex_hull(points)
	for index in range(hull.size()):
		hull[index] += anchor
	if hull.size() > 1 and hull[0] == hull[-1]:
		hull.remove_at(hull.size() - 1)
	return hull


## Districts, and main roads with their width, in `box`.
static func _blockers(region, box: Rect2) -> Array:
	var result: Array = []
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if layout != null and layout.bounds.intersects(box):
			result.append(layout.polygon)
	for link in region.road_links:
		if link.points.size() < 2 or link.road_class not in [Roads.ARTERIAL, Roads.COLLECTOR, Roads.HIGHWAY] or link.managed_neighborhood_id >= 0:
			continue
		if not Geography._bounds(link.points).grow(0.05).intersects(box):
			continue
		var anchor: Vector2 = link.points[0]
		var local := PackedVector2Array()
		for vertex in link.points:
			local.append(vertex - anchor)
		for strip in Geometry2D.offset_polyline(local, RoadLand.width_for(link.road_class) * 0.5, Geometry2D.JOIN_MITER, Geometry2D.END_SQUARE):
			var world := PackedVector2Array()
			for vertex in strip:
				world.append(vertex + anchor)
			result.append(world)
	return result


## The outline among offset results (the largest), or `fallback`.
static func _outer(parts: Array, fallback: PackedVector2Array) -> PackedVector2Array:
	var best: PackedVector2Array = fallback
	var best_area := -1.0
	for part in parts:
		var area: float = absf(Geography.polygon_area(part))
		if area > best_area:
			best_area = area
			best = part
	return best


static func _local(points: PackedVector2Array, anchor: Vector2) -> PackedVector2Array:
	var result := PackedVector2Array()
	for point in points:
		result.append(point - anchor)
	return result
