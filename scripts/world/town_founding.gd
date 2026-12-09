extends RefCounted
## Founds a town the way the player grows one: a frame of arterials (a square
## around the centre and a cross through it whose arms run on out of town),
## then infill. Each round takes the infill proposals for the land the frame
## encloses and builds them as established districts, until the town has its
## founding districts.

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const RoadNodeData = preload("res://scripts/simulation/road_node_data.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const StateGeography = preload("res://scripts/simulation/state_geography.gd")
const StreetNetwork = preload("res://scripts/simulation/street_network.gd")
const AreaGrowth = preload("res://scripts/simulation/area_growth_planner.gd")
const CityPlan = preload("res://scripts/simulation/city_street_plan.gd")

## Land per founding district the frame should enclose.
const KM2_PER_DISTRICT := 1.3
const MIN_SIDE_KM := 1.3
const MAX_SIDE_KM := 3.6
## How far the cross's arms run on past the square: their ends are where
## country roads leave town.
const ARM_KM := 0.6
const SAMPLE_KM := 0.1
const MAX_SLOPE := 0.17
const MAX_ROUNDS := 6
## Share of a frame's quarters with a corner cut out (an L-shaped district).
const NOTCH_SHARE := 0.35
## Blocks in the town's first and second park.
const PARK_BLOCKS := [2, 3]


## Lays the frame and founds the town's districts. Returns the districts.
static func found(region, city_id: int) -> Array:
	var city: Dictionary = region.cities[city_id]
	var count: int = int(city.get("initial_neighborhood_count", 1))
	if count <= 0:
		return []
	var frame: Dictionary = _choose_frame(region, city_id, count)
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
	city["founding"] = true
	# Founding ignores the network check: the country roads come afterwards.
	var rooted := PackedByteArray()
	for _round in range(MAX_ROUNDS):
		if created.size() >= count:
			break
		rooted.resize(region.road_nodes.size())
		rooted.fill(1)
		var proposals: Array[Dictionary] = AreaGrowth._plan_city(region, city_id, rooted)
		if proposals.is_empty():
			break
		var built_this_round := 0
		for proposal in proposals:
			if created.size() >= count:
				break
			# Proposals of one round can share a sliver; the next round plans
			# around what was built.
			if _overlaps(proposal.layout.polygon, created):
				continue
			var layout = proposal.layout
			# Proposals of a round are planned together: lay this one out
			# again beside the districts built so far, so a street on the
			# border between two of them is built once.
			if built_this_round > 0:
				var again: Dictionary = AreaGrowth.make_layout(region, city_id, proposal.piece)
				if int(again["frontage_id"]) >= 0 and not again["layout"].blocks.is_empty():
					layout = again["layout"]
			# One park in the town's first district and, in a town of three
			# or more districts, a larger one in its third.
			if created.size() == 0:
				_add_park(layout, region.generation_seed, PARK_BLOCKS[0])
			elif created.size() == 2:
				_add_park(layout, region.generation_seed, PARK_BLOCKS[1])
			created.append(_build_district(region, city_id, layout, created.is_empty()))
			built_this_round += 1
		if built_this_round == 0:
			break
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


## The square's side, turned to the angle (one of 12) whose frame crosses the
## least water, steep ground or land outside the town; smaller frames are
## tried when every angle is poor.
static func _choose_frame(region, city_id: int, count: int) -> Dictionary:
	var center: Vector2 = region.cities[city_id].center_km
	var side: float = clampf(sqrt(float(count) * KM2_PER_DISTRICT) * 1.15, MIN_SIDE_KM, MAX_SIDE_KM)
	var jitter: Dictionary = _jitter(region, city_id)
	var best: Dictionary = {}
	for scale in [1.0, 0.85, 0.7]:
		for step in range(12):
			var axis: Vector2 = Vector2.from_angle(float(step) * PI / 24.0)
			var frame: Dictionary = {"axis": axis, "half": side * scale * 0.5, "jitter": jitter}
			var bad := 0
			var total := 0
			for segment in _segments(center, frame):
				var points: PackedVector2Array = segment[2]
				var length: float = points[0].distance_to(points[1])
				for index in range(int(ceilf(length / SAMPLE_KM)) + 1):
					total += 1
					if not _dry(region, city_id, points[0].lerp(points[1], minf(1.0, float(index) * SAMPLE_KM / length))):
						bad += 1
			frame["bad"] = float(bad) / maxf(1.0, float(total))
			if best.is_empty() or frame.bad < best.bad:
				best = frame
		if not best.is_empty() and best.bad < 0.05:
			break
	return best if not best.is_empty() and best.bad < 0.6 else {}


## Per town, fixed: how far each main street reaches (as a share of the half
## side), and per quarter whether its outer corner is notched and by how much
## (shares of its two sides). Every frame angle is square: towns on a grid
## have right-angled districts, L-shaped where a corner is cut out.
static func _jitter(region, city_id: int) -> Dictionary:
	var rng := RandomNumberGenerator.new()
	rng.seed = hash("%d:town-frame:%d" % [region.generation_seed, city_id])
	var result: Dictionary = {}
	for side in range(4):
		result["e%d" % side] = rng.randf_range(-0.15, 0.15)
		result["n%d" % side] = Vector2(rng.randf_range(0.55, 0.8), rng.randf_range(0.55, 0.8)) if rng.randf() < NOTCH_SHARE else Vector2.ONE
	return result


static func _dry(region, city_id: int, point: Vector2) -> bool:
	return region.city_id_at_point(point) == city_id and not region.terrain.water_at(point) and region.terrain.slope_at(point) <= MAX_SLOPE


## Frame pieces as [from key, to key, points]. Keys name the frame's nodes:
## "c" the centre, "e0".."e3" the ends of the main streets on the ring,
## "a0".."a3" the arm ends, and per quarter q (between main streets q and
## q + 1) "k<q>" its outer corner or, when notched, "k<q>" the notch's inner
## corner with "p<q>" and "q<q>" its outer ones. All ring pieces run along
## the town grid, so every corner is square.
static func _segments(center: Vector2, frame: Dictionary) -> Array:
	var axis: Vector2 = frame.axis
	var half: float = frame.half
	var jitter: Dictionary = frame.get("jitter", {})
	var points: Dictionary = {"c": center}
	var reach: Array[float] = []
	var outs: Array[Vector2] = []
	for side in range(4):
		outs.append(axis.rotated(float(side) * PI * 0.5))
		reach.append(half * (1.0 + float(jitter.get("e%d" % side, 0.0))))
		points["e%d" % side] = center + outs[side] * reach[side]
		points["a%d" % side] = center + outs[side] * (reach[side] + ARM_KM)
	var result: Array = []
	for side in range(4):
		var edge := "e%d" % side
		result.append(["c", edge, PackedVector2Array([points.c, points[edge]])])
		result.append([edge, "a%d" % side, PackedVector2Array([points[edge], points["a%d" % side]])])
	for quarter in range(4):
		var next: int = (quarter + 1) % 4
		var x: float = reach[quarter]
		var y: float = reach[next]
		var notch: Vector2 = jitter.get("n%d" % quarter, Vector2.ONE)
		var at := func(u: float, v: float) -> Vector2: return center + outs[quarter] * u + outs[next] * v
		var corner := "k%d" % quarter
		var first := "e%d" % quarter
		var last := "e%d" % next
		if notch == Vector2.ONE:
			points[corner] = at.call(x, y)
			result.append([first, corner, PackedVector2Array([points[first], points[corner]])])
			result.append([last, corner, PackedVector2Array([points[last], points[corner]])])
			continue
		# Cut the corner out: (x, 0) -> (x, y·b) -> (x·a, y·b) -> (x·a, y) -> (0, y).
		var p := "p%d" % quarter
		var q := "q%d" % quarter
		points[p] = at.call(x, y * notch.y)
		points[corner] = at.call(x * notch.x, y * notch.y)
		points[q] = at.call(x * notch.x, y)
		result.append([first, p, PackedVector2Array([points[first], points[p]])])
		result.append([p, corner, PackedVector2Array([points[p], points[corner]])])
		result.append([corner, q, PackedVector2Array([points[corner], points[q]])])
		result.append([q, last, PackedVector2Array([points[q], points[last]])])
	return result


## Arterials along the frame's dry pieces; a piece that crosses water or steep
## ground is left out (the water closes the frame there instead).
static func _lay_frame(region, city_id: int, frame: Dictionary) -> void:
	var center: Vector2 = region.cities[city_id].center_km
	var nodes: Dictionary = {"c": region.city_hub_node_ids[city_id]}
	var bounds := Rect2(center, Vector2.ZERO)
	for segment in _segments(center, frame):
		var points: PackedVector2Array = segment[2]
		var dry := true
		var length: float = points[0].distance_to(points[1])
		for index in range(int(ceilf(length / SAMPLE_KM)) + 1):
			dry = dry and _dry(region, city_id, points[0].lerp(points[1], minf(1.0, float(index) * SAMPLE_KM / length)))
		if not dry:
			continue
		var ends: Array[int] = []
		for end in [0, 1]:
			var key: String = segment[end]
			if not nodes.has(key):
				var node = RoadNodeData.new()
				node.id = region.road_nodes.size()
				node.position_km = points[end]
				node.city_id = city_id
				region.road_nodes.append(node)
				nodes[key] = node.id
			ends.append(nodes[key])
		RoadPlanner._append_link(region, ends[0], ends[1], Roads.ARTERIAL, 1, points, region.road_owner_for_points(points, Roads.ARTERIAL))
		bounds = bounds.expand(points[0]).expand(points[1])
	region.cities[city_id]["frame_km"] = bounds


static func _overlaps(polygon: PackedVector2Array, districts: Array) -> bool:
	for neighborhood in districts:
		for part in Geometry2D.intersect_polygons(polygon, neighborhood.street_layout.polygon):
			if absf(StateGeography.polygon_area(part)) > 0.005:
				return true
	return false


## An established district on a proposal: the town's seed district takes the
## first, later ones are new districts. Residents, jobs and finished streets.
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
