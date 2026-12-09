extends RefCounted
## Street patterns by terrain and era (docs/organic_growth_plan.md §3.3, G6).
## Each growth site picks its own pattern:
## - Organic on hills: the lattice's inner corners are nudged by smooth noise,
##   so streets bend slightly and blocks vary;
## - Grid on flat land along an arterial (the chart as it is);
## - Fine grid in a financial district;
## - Loops at the edge of a grown town ("later era") or under a low-density
##   policy: long blocks, and some inner streets end as cul-de-sacs;
## - Industrial next to highways or industry: large blocks.
## Sites are bounded by arterials and collectors, so patterns meet at those
## roads or along a block edge, never mid-block.

const Policies = preload("res://scripts/simulation/growth_policies.gd")
const LandValue = preload("res://scripts/simulation/land_value.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const StreetLayoutOps = preload("res://scripts/simulation/street_layout_ops.gd")

const ORGANIC := "Organic"
const GRID := "Grid"
const FINE_GRID := "Fine grid"
const LOOPS := "Loops"
const INDUSTRIAL := "Industrial"
## Lattice variant per pattern (GridFamily): 1 skips every other row, 3 every
## other row and column.
const VARIANT := {ORGANIC: 0, GRID: 0, FINE_GRID: 0, LOOPS: 1, INDUSTRIAL: 3}

## Hills: slope above this (6%) at the site grows organic streets.
const ORGANIC_SLOPE := 0.06
## A town with this many households builds looping suburbs at its edge...
const SUBURB_HOUSEHOLDS := 4000
## ...beyond this distance from its centre.
const SUBURB_DISTANCE_KM := 1.3
const HIGHWAY_REACH_KM := 0.35
## Closeness to existing industry (the land value factor, 0–1) that makes
## a site industrial.
const INDUSTRY_NEAR := 0.6
## How far organic corners move (km).
const WARP_KM := 0.016
## Share of inner local streets a looping suburb leaves out.
const CUL_DE_SAC_SHARE := 0.22


## The pattern for a growth site and the reason, for the inspector.
static func choose(region, city_id: int, polygon: PackedVector2Array) -> String:
	var center: Vector2 = Geography._bounds(polygon).get_center()
	var here: Array = Policies.at(region, center)
	for policy in here:
		match String(policy.kind):
			"financial": return FINE_GRID
			"low_density": return LOOPS
			"industrial", "office_park": return INDUSTRIAL
	if region.terrain != null and region.terrain.slope_at(center) > ORGANIC_SLOPE:
		return ORGANIC
	for link in region.road_links:
		if link.road_class != Roads.HIGHWAY:
			continue
		for index in range(1, link.points.size()):
			if center.distance_to(Geometry2D.get_closest_point_to_segment(center, link.points[index - 1], link.points[index])) < HIGHWAY_REACH_KM:
				return INDUSTRIAL
	var factors: Dictionary = LandValue.sample(region, city_id, center)
	if float(factors.get("industry", 0.0)) >= INDUSTRY_NEAR:
		return INDUSTRIAL
	var households := 0
	for neighborhood in region.neighborhoods:
		if neighborhood.city_id == city_id:
			households += neighborhood.households
	if households >= SUBURB_HOUSEHOLDS and center.distance_to(region.cities[city_id]["center_km"]) > SUBURB_DISTANCE_KM:
		return LOOPS
	return GRID


## Shapes a filled lattice after its pattern. `fixed` holds node ids that must
## not move (on the outline or an arterial).
static func shape(layout, pattern: String, fixed: Dictionary, seed_value: int) -> void:
	if pattern == ORGANIC:
		_warp(layout, fixed, seed_value)


## After the layout's access and collectors are in place: looping suburbs
## leave some inner local streets out, as long as every block stays reachable.
static func finish(layout, pattern: String, seed_value: int) -> void:
	if pattern == LOOPS:
		_cul_de_sacs(layout, seed_value)


static func _warp(layout, fixed: Dictionary, seed_value: int) -> void:
	var noise := FastNoiseLite.new()
	noise.seed = seed_value
	noise.frequency = 6.0 # per km: a bend every ~150 m
	for node_id in range(layout.nodes.size()):
		if fixed.has(node_id):
			continue
		var point: Vector2 = layout.nodes[node_id]
		if not Geometry2D.is_point_in_polygon(point, layout.polygon):
			continue
		var offset := Vector2(noise.get_noise_2d(point.x, point.y), noise.get_noise_2d(point.x + 31.7, point.y - 12.3)) * WARP_KM
		var moved: Vector2 = point + offset
		if Geometry2D.is_point_in_polygon(moved, layout.polygon):
			layout.nodes[node_id] = moved
	for block in layout.blocks:
		var polygon := PackedVector2Array()
		for node_id in block["nodes"]:
			polygon.append(layout.nodes[int(node_id)])
		if polygon.size() >= 3 and not StreetLayoutOps.triangulate(polygon).is_empty():
			block["polygon"] = polygon
			block["area_ha"] = Geography.polygon_area(polygon) * 100.0
	for edge_id in range(layout.edges.size()):
		var edge: Vector2 = layout.edges[edge_id]
		layout.lengths[edge_id] = layout.nodes[int(edge.x)].distance_to(layout.nodes[int(edge.y)])


static func _cul_de_sacs(layout, seed_value: int) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var candidates: Array[int] = []
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id) or layout.classes[edge_id] != Roads.LOCAL:
			continue
		var edge: Vector2 = layout.edges[edge_id]
		if layout.arterial_nodes.has(int(edge.x)) or layout.arterial_nodes.has(int(edge.y)):
			continue
		candidates.append(edge_id)
	var target: int = roundi(candidates.size() * CUL_DE_SAC_SHARE)
	var reachable: int = _reachable_blocks(layout)
	var closed := 0
	while closed < target and not candidates.is_empty():
		var edge_id: int = candidates.pop_at(rng.randi_range(0, candidates.size() - 1))
		layout.closed_edges[edge_id] = true
		if _reachable_blocks(layout) >= reachable:
			closed += 1
		else:
			layout.closed_edges.erase(edge_id)


## Blocks touching a node reachable from the frontage over open streets.
static func _reachable_blocks(layout) -> int:
	var neighbours: Dictionary = {}
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id):
			continue
		var edge: Vector2 = layout.edges[edge_id]
		for pair in [[int(edge.x), int(edge.y)], [int(edge.y), int(edge.x)]]:
			if not neighbours.has(pair[0]):
				neighbours[pair[0]] = []
			neighbours[pair[0]].append(pair[1])
	var seen: Dictionary = {}
	var queue: Array = []
	for node_id in layout.arterial_nodes:
		seen[int(node_id)] = true
		queue.append(int(node_id))
	while not queue.is_empty():
		var current: int = queue.pop_back()
		for next in neighbours.get(current, []):
			if not seen.has(next):
				seen[next] = true
				queue.append(next)
	var count := 0
	for block in layout.blocks:
		for node_id in block["nodes"]:
			if seen.has(int(node_id)):
				count += 1
				break
	return count
