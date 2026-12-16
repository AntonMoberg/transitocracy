extends RefCounted
## Founds a town the way the player grows one: a cross of arterials through
## the centre whose arms run on out of town, and predefined districts
## (DistrictTemplates) packed edge to edge around it. The town is laid out on
## a lattice of MODULE_CELLS-cell squares from the cross: each district covers
## whole squares (one, two, four, or three in an L), so neighbours share their
## borders and no land is left between them.

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const RoadNodeData = preload("res://scripts/simulation/road_node_data.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const StateGeography = preload("res://scripts/simulation/state_geography.gd")
const StreetNetwork = preload("res://scripts/simulation/street_network.gd")
const AreaGrowth = preload("res://scripts/simulation/area_growth_planner.gd")
const CityPlan = preload("res://scripts/simulation/city_street_plan.gd")
const Templates = preload("res://scripts/simulation/district_templates.gd")
const Fabric = preload("res://scripts/simulation/urban_fabric.gd")

## How far the cross's arms run on past the founding districts: room for the
## player's first districts along them.
const ARM_KM := 0.6
const SAMPLE_KM := 0.1
const MAX_SLOPE := 0.17
## The lattice square: 8 cells (320 m), which blocks of 2, 4 and 8 cells
## divide.
const MODULE_CELLS := 8
## Downtown: the four squares at the cross, in small blocks: square 80 m
## blocks (Portland, Salt Lake's halves) or 120 × 80 m ones (San Francisco,
## Chicago's Loop), as many town centres have. A square is not a whole
## number of the long blocks: its last one is short.
const DOWNTOWN_BLOCKS := [[2, 2], [3, 2]]
## The districts around downtown: [shape, footprint in squares, weight].
const KINDS := [["rect", [2, 1], 5], ["rect", [2, 2], 3], ["l", [2, 2], 2], ["rect", [1, 1], 2]]
## Their block sizes, [cells, weight]; industrial lots only away from the
## centre.
## By ring (share of the town's radius, docs/city_fabric_plan.md): small
## blocks near the core, standard ones further out, deep suburban blocks and
## large industrial ones at the edge.
const BLOCKS_BY_RING := [
	[0.55, [[[2, 2], 2], [[4, 2], 3]]],
	[0.85, [[[4, 2], 1]]],
	[INF, [[[4, 2], 2], [[4, 4], 2]]],
]
const INDUSTRIAL_BLOCK := [8, 4]
## Squares further than this many times the target radius are not tried.
const REACH_FACTOR := 1.6
## Land a town founds per founding district it is given (the founding
## district count sets the town's size; districts are smaller than that).
const KM2_PER_DISTRICT := 1.1
## The player's town founds this much more land than others of its count.
const START_TOWN_SCALE := 1.25
## Blocks in the town's first and second park.
const PARK_BLOCKS := [2, 3]


## Lays the cross and founds the town's districts. Returns the districts.
static func found(region, city_id: int) -> Array:
	var city: Dictionary = region.cities[city_id]
	var count: int = int(city.get("initial_neighborhood_count", 1))
	if count <= 0:
		return []
	var target_km2: float = float(count) * KM2_PER_DISTRICT * (START_TOWN_SCALE if city_id == region.start_city_id else 1.0)
	var frame: Dictionary = _choose_frame(region, city_id, target_km2)
	if frame.is_empty():
		region.generation_errors.append("No dry land to found %s on." % city.name)
		return []
	var plan: Dictionary = CityPlan.guide(region, city_id, city.center_km)
	plan["axis"] = frame.axis
	plan["origin"] = city.center_km
	plan.erase("plan_key")
	city["street_plan"] = plan
	city["street_axis"] = frame.axis
	# The gradient from the core to the suburbs spans the founded town.
	city["fabric_radius_km"] = sqrt(target_km2 / PI)
	_lay_frame(region, city_id, frame)
	city.erase("industry_bearing")
	city["industry_bearing"] = Fabric.industry_bearing(region, city_id)
	region.road_geometry_revision += 1
	region.street_spatial_cache = {}
	var created: Array = []
	var land := 0.0
	city["founding"] = true
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("%d:town-districts:%d" % [region.generation_seed, city_id])
	var center: Vector2 = city.center_km
	var module_km: float = float(MODULE_CELLS) * Templates.CELL_KM
	var radius: float = sqrt(target_km2 / PI) * REACH_FACTOR
	var squares: Array[Vector2i] = []
	var span: int = ceili(radius / module_km) + 1
	for j in range(-span, span):
		for i in range(-span, span):
			if _square_center(center, frame.axis, Vector2i(i, j)).distance_to(center) <= radius:
				squares.append(Vector2i(i, j))
	squares.sort_custom(func(x: Vector2i, y: Vector2i) -> bool: return _square_center(center, frame.axis, x).distance_squared_to(center) < _square_center(center, frame.axis, y).distance_squared_to(center))
	var taken: Dictionary = {}
	# Passes over the squares, nearest the centre first: a square that has no
	# road beside it yet may have one after the next ring is built.
	var progress := true
	while progress and land < target_km2:
		progress = false
		for square in squares:
			if land >= target_km2:
				break
			if taken.has(square):
				continue
			var generated: Dictionary = _district_on(region, city_id, frame.axis, square, taken, rng)
			if generated.is_empty():
				continue
			progress = true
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


## The middle of lattice square `square`: squares run from the centre along
## the cross, x along `axis`, y along axis.orthogonal().
static func _square_center(center: Vector2, axis: Vector2, square: Vector2i) -> Vector2:
	var module_km: float = float(MODULE_CELLS) * Templates.CELL_KM
	return center + (axis * (float(square.x) + 0.5) + axis.orthogonal() * (float(square.y) + 0.5)) * module_km


## A district covering `square` and other free squares, built if it can be:
## downtown at the cross, else kinds and block sizes drawn at random, each
## tried turned four ways and shifted over the square. Marks its squares
## taken. Returns make_layout's result or {}.
static func _district_on(region, city_id: int, axis: Vector2, square: Vector2i, taken: Dictionary, rng: RandomNumberGenerator) -> Dictionary:
	var center: Vector2 = region.cities[city_id].center_km
	var downtown: bool = square.x in [-1, 0] and square.y in [-1, 0]
	var kinds: Array = [["rect", [1, 1], 1]] if downtown else _shuffled(KINDS, rng)
	# The town's downtown block, and which way its long side runs: the same
	# in all four squares.
	var town_pick: int = posmod(hash("%d:downtown-block:%d" % [region.generation_seed, city_id]), 1000)
	var block: Array = DOWNTOWN_BLOCKS[town_pick % DOWNTOWN_BLOCKS.size()]
	if not downtown:
		block = _ring_block(region.cities[city_id], _square_center(center, axis, square), rng)
	var outs: Array[Vector2] = _outs(axis)
	var turn0: int = rng.randi_range(0, 3)
	if downtown and int(block[0]) != int(block[1]):
		turn0 = ((town_pick / 10) % 2) + 2 * (turn0 % 2)
	for kind in kinds:
		var footprint: Array = kind[1]
		for turn_index in range(4):
			var turn: int = (turn0 + turn_index) % 4
			# Long downtown blocks keep the town's direction.
			if downtown and int(block[0]) != int(block[1]) and turn % 2 != turn0 % 2:
				continue
			var placement_axis: Vector2 = outs[turn]
			# Along the placement axis the footprint spans fw squares on even
			# turns, fh on odd ones.
			var along: int = footprint[0] if turn % 2 == 0 else footprint[1]
			var across: int = footprint[1] if turn % 2 == 0 else footprint[0]
			var lattice_w: int = footprint[0]
			var lattice_h: int = footprint[1]
			if turn % 2 == 1:
				lattice_w = footprint[1]
				lattice_h = footprint[0]
			var size_blocks: Array = [along * MODULE_CELLS / int(block[0]), across * MODULE_CELLS / int(block[1])]
			if downtown:
				size_blocks = [ceili(float(along * MODULE_CELLS) / float(block[0])), ceili(float(across * MODULE_CELLS) / float(block[1]))]
			# An L of three squares: legs one square thick, which one arm
			# size gives only with square blocks.
			if kind[0] == "l":
				if int(block[0]) != int(block[1]):
					break
				size_blocks.append(MODULE_CELLS / int(block[0]))
			var template_id: String = Templates.make_id(kind[0], block, size_blocks)
			for dy in range(lattice_h):
				for dx in range(lattice_w):
					var low := Vector2i(square.x - dx, square.y - dy)
					var placement: Dictionary = _placement_over(center, axis, low, Vector2i(lattice_w, lattice_h), template_id, placement_axis)
					# Downtown blocks that do not divide the square: the
					# template is cut to it, its last blocks short.
					if downtown and (MODULE_CELLS % int(block[0]) != 0 or MODULE_CELLS % int(block[1]) != 0):
						placement["legs"] = Vector2(float(along), float(across)) * float(MODULE_CELLS) * Templates.CELL_KM
					var covered: Array[Vector2i] = _covered(center, axis, low, Vector2i(lattice_w, lattice_h), placement)
					if not covered.has(square) or covered.any(func(other: Vector2i) -> bool: return taken.has(other)):
						continue
					if not Templates.check(region, city_id, placement).is_empty():
						continue
					var generated: Dictionary = Templates.buildable(region, city_id, placement)
					if generated.is_empty() or int(generated.frontage_id) < 0 or generated.layout.blocks.is_empty():
						continue
					for other in covered:
						taken[other] = true
					return generated
	return {}


## The block size for a district around `point`: by ring, and large
## industrial blocks in the town's industrial sector at its edge.
static func _ring_block(city: Dictionary, point: Vector2, rng: RandomNumberGenerator) -> Array:
	var radius: float = maxf(0.3, float(city.get("fabric_radius_km", 1.0)))
	var offset: Vector2 = point - city.center_km
	var ring: float = offset.length() / radius
	if ring >= Fabric.INDUSTRY_FROM and absf(angle_difference(offset.angle(), float(city.get("industry_bearing", 0.0)))) < Fabric.INDUSTRY_SECTOR * 0.5:
		return INDUSTRIAL_BLOCK
	for option in BLOCKS_BY_RING:
		if ring < float(option[0]):
			return _shuffled(option[1], rng)[0][0]
	return [4, 2]


## The placement of `template_id` turned to `placement_axis` that fills the
## lattice box from square `low`, `size` squares.
static func _placement_over(center: Vector2, axis: Vector2, low: Vector2i, size: Vector2i, template_id: String, placement_axis: Vector2) -> Dictionary:
	var module_km: float = float(MODULE_CELLS) * Templates.CELL_KM
	var normal: Vector2 = axis.orthogonal()
	var corners: Array = []
	for corner in [Vector2i(0, 0), Vector2i(1, 0), Vector2i(1, 1), Vector2i(0, 1)]:
		corners.append(center + (axis * float(low.x + corner.x * size.x) + normal * float(low.y + corner.y * size.y)) * module_km)
	# The placement grows along its axis and that axis's orthogonal: its
	# origin is the box corner furthest back along both.
	var origin: Vector2 = corners[0]
	var best := INF
	for corner in corners:
		var score: float = corner.dot(placement_axis) + corner.dot(placement_axis.orthogonal())
		if score < best:
			best = score
			origin = corner
	return {"template": template_id, "origin": origin, "axis": placement_axis}


## The squares of the box a placement's outline covers.
static func _covered(center: Vector2, axis: Vector2, low: Vector2i, size: Vector2i, placement: Dictionary) -> Array[Vector2i]:
	var polygon: PackedVector2Array = Templates.outline(placement)
	var result: Array[Vector2i] = []
	for y in range(size.y):
		for x in range(size.x):
			var square := Vector2i(low.x + x, low.y + y)
			if Geometry2D.is_point_in_polygon(_square_center(center, axis, square), polygon):
				result.append(square)
	return result


## `options` ([value, weight] pairs) in a weighted random order.
static func _shuffled(options: Array, rng: RandomNumberGenerator) -> Array:
	var left: Array = options.duplicate()
	var result: Array = []
	while not left.is_empty():
		var total := 0.0
		for option in left:
			total += float(option[-1])
		var pick: float = rng.randf() * total
		var index := 0
		while index < left.size() - 1 and pick > float(left[index][-1]):
			pick -= float(left[index][-1])
			index += 1
		result.append(left[index])
		left.remove_at(index)
	return result


## The cross's directions: out[side] = axis turned side quarter turns.
static func _outs(axis: Vector2) -> Array[Vector2]:
	var outs: Array[Vector2] = []
	for side in range(4):
		outs.append(axis.rotated(float(side) * PI * 0.5))
	return outs


## The cross turned to the angle (one of 12) whose arms and the land around
## the centre cross the least water, steep ground or land outside the town.
## Each arm reaches ARM_KM past the town's expected edge.
static func _choose_frame(region, city_id: int, target_km2: float) -> Dictionary:
	var center: Vector2 = region.cities[city_id].center_km
	var radius: float = sqrt(target_km2 / PI)
	var best: Dictionary = {}
	for step in range(12):
		var axis: Vector2 = Vector2.from_angle(float(step) * PI / 24.0)
		var outs: Array[Vector2] = _outs(axis)
		var reach: Array[float] = [0.0, 0.0, 0.0, 0.0]
		var bad := 0
		var total := 0
		for side in range(4):
			reach[side] = maxf(radius * 1.1, sqrt(target_km2) * 0.55) + ARM_KM
			var length: float = reach[side]
			for index in range(int(ceilf(length / SAMPLE_KM)) + 1):
				total += 1
				if not _dry(region, city_id, center + outs[side] * minf(length, float(index) * SAMPLE_KM)):
					bad += 1
		for y in range(-5, 6):
			for x in range(-5, 6):
				var point: Vector2 = center + (axis * float(x) + axis.orthogonal() * float(y)) * radius / 5.0
				if point.distance_to(center) > radius:
					continue
				total += 1
				if not _dry(region, city_id, point):
					bad += 1
		var frame: Dictionary = {"axis": axis, "reach": reach, "bad": float(bad) / maxf(1.0, float(total))}
		if best.is_empty() or frame.bad < best.bad:
			best = frame
	return best if not best.is_empty() and best.bad < 0.6 else {}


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
		RoadPlanner._append_link(region, hub, node.id, Roads.ARTERIAL, Roads.default_lanes(Roads.ARTERIAL), points, region.road_owner_for_points(points, Roads.ARTERIAL))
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
	for field in ["neighborhood_development_connected"]:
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
