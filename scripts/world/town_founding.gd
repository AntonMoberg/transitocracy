extends RefCounted
## Founds a town the way the player grows one: a cross of arterials through
## the centre whose arms run on out of town, and predefined districts
## (DistrictTemplates) fitted into its corners, then snapped on beside them
## until the town has its founding districts.

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const RoadNodeData = preload("res://scripts/simulation/road_node_data.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const StateGeography = preload("res://scripts/simulation/state_geography.gd")
const StreetNetwork = preload("res://scripts/simulation/street_network.gd")
const AreaGrowth = preload("res://scripts/simulation/area_growth_planner.gd")
const CityPlan = preload("res://scripts/simulation/city_street_plan.gd")
const Templates = preload("res://scripts/simulation/district_templates.gd")

## How far the cross's arms run on past the founding districts: room for the
## player's first districts along them.
const ARM_KM := 0.6
const SAMPLE_KM := 0.1
const MAX_SLOPE := 0.17
## The centre quarter is downtown; the others draw from STARTERS.
const DOWNTOWN := "downtown"
const STARTERS := ["rows_square", "rows_long", "square_blocks", "l_shape", "rows_square"]
## Shapes of the districts around the corners.
const RING_TEMPLATES := ["rows_square", "rows_long", "square_blocks", "l_shape", "t_shape", "flowing_square", "garden_hexagon", "village_octagon", "rows_square", "square_blocks"]
## Districts beyond the four corners: at most this many attempts, each
## trying up to MAX_TRIES spots.
const MAX_EXTRA := 60
const MAX_TRIES := 60
## Land a town founds per founding district it is given (the founding
## district count sets the town's size; districts are smaller than that).
const KM2_PER_DISTRICT := 1.1
## Blocks in the town's first and second park.
const PARK_BLOCKS := [2, 3]


## Lays the cross and founds the town's districts. Returns the districts.
static func found(region, city_id: int) -> Array:
	var city: Dictionary = region.cities[city_id]
	var count: int = int(city.get("initial_neighborhood_count", 1))
	if count <= 0:
		return []
	var picks: Array = _picks(region, city_id)
	var target_km2: float = float(count) * KM2_PER_DISTRICT
	var frame: Dictionary = _choose_frame(region, city_id, picks, target_km2)
	if frame.is_empty():
		region.generation_errors.append("No dry land to found %s on." % city.name)
		return []
	var plan: Dictionary = CityPlan.guide(region, city_id, city.center_km)
	plan["axis"] = frame.axis
	plan["origin"] = city.center_km
	plan.erase("plan_key")
	city["street_plan"] = plan
	city["street_axis"] = frame.axis
	_lay_frame(region, city_id, frame)
	region.road_geometry_revision += 1
	region.street_spatial_cache = {}
	var created: Array = []
	var land := 0.0
	city["founding"] = true
	var placements: Array = frame.corners.duplicate()
	var attempt := 0
	while land < target_km2 and attempt < MAX_EXTRA:
		var generated: Dictionary = {}
		if not placements.is_empty():
			var placement: Dictionary = placements.pop_front()
			if Templates.check(region, city_id, placement).is_empty():
				generated = Templates.buildable(region, city_id, placement)
		else:
			generated = _next_beside(region, city_id, created, attempt)
			attempt += 1
			if generated.is_empty():
				continue
		if generated.is_empty() or int(generated.frontage_id) < 0 or generated.layout.blocks.is_empty():
			continue
		var layout = generated.layout
		# One park in the town's first district and, in a town of three or
		# more districts, a larger one in its third.
		if created.size() == 0:
			_add_park(layout, region.generation_seed, PARK_BLOCKS[0])
		elif created.size() == 2:
			_add_park(layout, region.generation_seed, PARK_BLOCKS[1])
		created.append(_build_district(region, city_id, layout, created.is_empty()))
		land += StateGeography.polygon_area(layout.polygon)
		region.road_geometry_revision += 1
		region.street_spatial_cache = {}
	# A cramped town keeps the districts that fitted; only the player's town
	# must have one.
	if created.is_empty() and city_id == region.start_city_id:
		region.generation_errors.append("%s has no room for its founding districts." % city.name)
	city.erase("founding")
	city["initial_neighborhood_count"] = created.size()
	if created.is_empty():
		for neighborhood_id in city.neighborhood_ids:
			StateGeography.initialize_neighborhood_development(region, region.neighborhoods[neighborhood_id])
	return created


## The templates of the four corners, fixed per town: downtown first.
static func _picks(region, city_id: int) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("%d:town-districts:%d" % [region.generation_seed, city_id])
	var result: Array = [DOWNTOWN]
	for _index in range(3):
		result.append(STARTERS[rng.randi_range(0, STARTERS.size() - 1)])
	var turn: int = rng.randi_range(0, 3)
	return result.slice(4 - turn) + result.slice(0, 4 - turn) if turn > 0 else result


## The cross's directions: out[side] = axis turned side quarter turns.
static func _outs(axis: Vector2) -> Array[Vector2]:
	var outs: Array[Vector2] = []
	for side in range(4):
		outs.append(axis.rotated(float(side) * PI * 0.5))
	return outs


## The district in quarter q (between arms q and q + 1), its corner on the
## centre and its edges along the two arms.
static func _corner(center: Vector2, axis: Vector2, quarter: int, template_id: String) -> Dictionary:
	var outs: Array[Vector2] = _outs(axis)
	# A placement's y runs along axis.orthogonal(), a quarter turn back from
	# its x: x along arm q + 1 puts y along arm q.
	return {"template": template_id, "origin": center, "axis": outs[(quarter + 1) % 4]}


## The cross turned to the angle (one of 12) whose districts and arms cross
## the least water, steep ground or land outside the town. Each arm reaches
## ARM_KM past the districts beside it.
static func _choose_frame(region, city_id: int, picks: Array, target_km2: float) -> Dictionary:
	var center: Vector2 = region.cities[city_id].center_km
	var best: Dictionary = {}
	for step in range(12):
		var axis: Vector2 = Vector2.from_angle(float(step) * PI / 24.0)
		var outs: Array[Vector2] = _outs(axis)
		var corners: Array = []
		var reach: Array[float] = [0.0, 0.0, 0.0, 0.0]
		for quarter in range(4):
			var placement: Dictionary = _corner(center, axis, quarter, picks[quarter])
			corners.append(placement)
			for point in Templates.outline(placement):
				for side in [quarter, (quarter + 1) % 4]:
					reach[side] = maxf(reach[side], (point - center).dot(outs[side]))
		var bad := 0
		var total := 0
		for side in range(4):
			reach[side] = maxf(reach[side], sqrt(target_km2) * 0.55) + ARM_KM
			var length: float = reach[side]
			for index in range(int(ceilf(length / SAMPLE_KM)) + 1):
				total += 1
				if not _dry(region, city_id, center + outs[side] * minf(length, float(index) * SAMPLE_KM)):
					bad += 1
		for placement in corners:
			var polygon: PackedVector2Array = Templates.outline(placement)
			var box: Rect2 = StateGeography._bounds(polygon)
			for y in range(6):
				for x in range(6):
					var point: Vector2 = box.position + box.size * Vector2(x + 0.5, y + 0.5) / 6.0
					if Geometry2D.is_point_in_polygon(point, polygon):
						total += 1
						if not _dry(region, city_id, point):
							bad += 1
		var frame: Dictionary = {"axis": axis, "reach": reach, "corners": corners, "bad": float(bad) / maxf(1.0, float(total))}
		if best.is_empty() or frame.bad < best.bad:
			best = frame
	return best if not best.is_empty() and best.bad < 0.6 else {}


## The next district beside the town: a shape drawn for this attempt, tried
## just outside each edge of the districts built so far, nearest the centre
## first, snapped onto them. The first that can be built wins: the town grows
## compact, ring by ring. Returns make_layout's result or {}.
static func _next_beside(region, city_id: int, built: Array, attempt: int) -> Dictionary:
	var center: Vector2 = region.cities[city_id].center_km
	var template_id: String = RING_TEMPLATES[hash("%d:%d:ring" % [region.generation_seed, attempt]) % RING_TEMPLATES.size()]
	var half: float = Templates.size_km(Templates.by_id(template_id)).length() * 0.5
	var cursors: Array = []
	for neighborhood in built:
		var polygon: PackedVector2Array = neighborhood.street_layout.polygon
		for index in range(polygon.size()):
			var a: Vector2 = polygon[index]
			var b: Vector2 = polygon[(index + 1) % polygon.size()]
			if a.distance_to(b) < 0.1:
				continue
			var middle: Vector2 = (a + b) * 0.5
			# Outward: away from the district's own middle.
			var normal: Vector2 = (b - a).normalized().orthogonal()
			if normal.dot(middle - neighborhood.street_layout.bounds.get_center()) < 0.0:
				normal = -normal
			for along in [-0.3, 0.0, 0.3]:
				var cursor: Vector2 = middle + (b - a) * along + normal * (half * 0.75 + 0.02)
				cursors.append(cursor)
	cursors.sort_custom(func(x: Vector2, y: Vector2) -> bool: return x.distance_to(center) < y.distance_to(center))
	var tried := 0
	for cursor in cursors:
		if tried >= MAX_TRIES:
			break
		# Spots on built land cannot take a district.
		if built.any(func(n) -> bool: return n.street_layout.bounds.has_point(cursor) and Geometry2D.is_point_in_polygon(cursor, n.street_layout.polygon)):
			continue
		tried += 1
		var placement: Dictionary = Templates.snap(region, city_id, template_id, cursor, attempt)
		if placement.is_empty() or placement.snapped.is_empty() or not Templates.check(region, city_id, placement).is_empty():
			continue
		var generated: Dictionary = Templates.buildable(region, city_id, placement)
		if not generated.is_empty():
			return generated
	return {}


static func _dry(region, city_id: int, point: Vector2) -> bool:
	return region.city_id_at_point(point) == city_id and not region.terrain.water_at(point) and region.terrain.slope_at(point) <= MAX_SLOPE


## The cross: from the centre "c" an arterial out along each side to "a<side>",
## as [from key, to key, points].
static func _segments(center: Vector2, frame: Dictionary) -> Array:
	var outs: Array[Vector2] = _outs(frame.axis)
	var result: Array = []
	for side in range(4):
		result.append(["c", "a%d" % side, PackedVector2Array([center, center + outs[side] * float(frame.reach[side])])])
	return result


## Arterials along the cross, each cut back where it first meets water or
## steep ground.
static func _lay_frame(region, city_id: int, frame: Dictionary) -> void:
	var center: Vector2 = region.cities[city_id].center_km
	var hub: int = region.city_hub_node_ids[city_id]
	var bounds := Rect2(center, Vector2.ZERO)
	for segment in _segments(center, frame):
		var points: PackedVector2Array = segment[2]
		var length: float = points[0].distance_to(points[1])
		var dry_length := 0.0
		for index in range(1, int(ceilf(length / SAMPLE_KM)) + 1):
			var along: float = minf(length, float(index) * SAMPLE_KM)
			if not _dry(region, city_id, points[0].lerp(points[1], along / length)):
				break
			dry_length = along
		if dry_length < 0.2:
			continue
		points[1] = points[0].lerp(points[1], dry_length / length)
		var node = RoadNodeData.new()
		node.id = region.road_nodes.size()
		node.position_km = points[1]
		node.city_id = city_id
		region.road_nodes.append(node)
		RoadPlanner._append_link(region, hub, node.id, Roads.ARTERIAL, 1, points, region.road_owner_for_points(points, Roads.ARTERIAL))
		bounds = bounds.expand(points[1])
	region.cities[city_id]["frame_km"] = bounds


## An established district on a placed layout: the town's seed district
## takes the first, later ones are new districts. Residents, jobs and finished streets.
static func _build_district(region, city_id: int, layout, first: bool):
	var polygon: PackedVector2Array = layout.polygon
	var area_center: Vector2 = StateGeography._bounds(polygon).get_center()
	var grid: Vector2i = StateGeography.cell_grid_at_point(region.generation_seed, area_center)
	var neighborhood
	if first and not region.cities[city_id].neighborhood_ids.is_empty():
		neighborhood = region.neighborhoods[region.cities[city_id].neighborhood_ids[0]]
		var district = region.jurisdictions[neighborhood.jurisdiction_id]
		district.polygon_km = polygon
		StateGeography.update_bounds(district)
		neighborhood.position_km = district.center_km
		neighborhood.cell_grid = grid
		neighborhood.land_area_ha = StateGeography.polygon_area(polygon) * 100.0
	else:
		neighborhood = RegionGenerator.append_neighborhood(region, city_id, polygon, grid, false)
		_add_gateway(region, neighborhood)
	neighborhood.developable_area_ha = minf(105.0, neighborhood.land_area_ha) * (region.terrain.buildable_fraction(polygon) if region.terrain != null else 1.0)
	RegionGenerator.populate_founding_district(region, neighborhood)
	StateGeography.initialize_neighborhood_development(region, neighborhood)
	# Proposal keys name land by its place on the area's chart; the land left
	# beside a district can be proposed under the same key later.
	layout.key = "district:%d" % neighborhood.id
	StreetNetwork.attach(region, neighborhood, layout, true)
	return neighborhood


## Road graph records for a district made after the road network: its gateway
## node, and the per-district arrays that exist at this point.
static func _add_gateway(region, neighborhood) -> void:
	var node = RoadNodeData.new()
	node.id = region.road_nodes.size()
	node.position_km = neighborhood.position_km
	node.kind = "Neighborhood"
	node.neighborhood_id = neighborhood.id
	node.city_id = neighborhood.city_id
	region.road_nodes.append(node)
	region.neighborhood_gateway_node_ids.append(node.id)
	region.neighborhood_spoke_link_ids.append(-1)
	for field in ["neighborhood_development_connected", "neighborhood_accessible"]:
		var values: PackedByteArray = region.get(field)
		if values.size() == neighborhood.id:
			values.append(0)
			region.set(field, values)
	if region.accessibility.size() == neighborhood.id:
		region.accessibility.append(0.0)


## Marks `wanted` adjoining whole blocks near the district's middle as a
## municipal park and retires the local streets inside it.
static func _add_park(layout, seed_value: int, wanted: int) -> void:
	var areas: Array[float] = []
	for block in layout.blocks:
		if not block.park and not block.get("demolished", false):
			areas.append(float(block.area_ha))
	if areas.size() < wanted + 4:
		return
	areas.sort()
	# Whole blocks only: clipped corner pieces make ragged parks.
	var whole: float = areas[areas.size() / 2] * 0.8
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("%d:park:%s" % [seed_value, layout.key])
	var bounds: Rect2 = StateGeography._bounds(layout.polygon)
	var hint: Vector2 = bounds.get_center() + Vector2(rng.randf_range(-0.2, 0.2), rng.randf_range(-0.2, 0.2)) * bounds.size
	var chosen: Array[int] = []
	while chosen.size() < wanted:
		var next := -1
		var best := INF
		for id in range(layout.blocks.size()):
			var block: Dictionary = layout.blocks[id]
			if chosen.has(id) or block.park or block.get("demolished", false) or float(block.area_ha) < whole:
				continue
			if not chosen.is_empty() and not chosen.any(func(other: int) -> bool: return _shared_side(layout.blocks[other].polygon, block.polygon)):
				continue
			var distance: float = StateGeography._bounds(block.polygon).get_center().distance_to(hint)
			if distance < best:
				best = distance
				next = id
		if next < 0:
			break
		chosen.append(next)
	for id in chosen:
		var block: Dictionary = layout.blocks[id]
		block.park = true
		block["park_kind"] = "Municipal"
		layout.blocks[id] = block
	var streets = preload("res://scripts/simulation/park_streets.gd")
	streets.apply_layout(layout, streets.plan(layout, streets.index_blocks([layout], [ALL_PHASES]), ALL_PHASES))


const ALL_PHASES := 1000000


static func _shared_side(first: PackedVector2Array, second: PackedVector2Array) -> bool:
	for i in range(first.size()):
		var a: Vector2 = first[i]
		var delta: Vector2 = first[(i + 1) % first.size()] - a
		if delta.length() < .01:
			continue
		var axis := delta.normalized()
		for j in range(second.size()):
			var p: Vector2 = second[j] - a
			var q: Vector2 = second[(j + 1) % second.size()] - a
			if absf(p.cross(axis)) > .003 or absf(q.cross(axis)) > .003:
				continue
			if minf(delta.length(), maxf(p.dot(axis), q.dot(axis))) - maxf(0, minf(p.dot(axis), q.dot(axis))) > .01:
				return true
	return false
