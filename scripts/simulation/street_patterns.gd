extends RefCounted
## Street patterns by terrain and era (docs/organic_growth_plan.md §3.3, G6).
## Each growth site picks its own pattern:
## - Organic on steep hills: the lattice's inner corners are nudged by smooth
##   noise, fading out towards the district's edge, so streets bend slightly
##   inside but meet the edge square;
## - Grid on flat land along an arterial (the chart as it is);
## - Fine grid in a financial district;
## - Loops at the edge of a grown town ("later era") or under a low-density
##   policy: the grid stays square, but some inner streets end as cul-de-sacs (blocks keep the town's size: suburbs in grid cities keep
##   80–100 m deep blocks, they do not double them);
## - Industrial next to highways or industry: large lots in the town's blocks.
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
## other row and column. Industry keeps the town's blocks: they already hold
## a few large lots each.
const VARIANT := {ORGANIC: 0, GRID: 0, FINE_GRID: 0, LOOPS: 0, INDUSTRIAL: 0}

## Hills: slope above this (12%) at the site grows organic streets.
const ORGANIC_SLOPE := 0.12
## A town with this many households builds looping suburbs at its edge...
const SUBURB_HOUSEHOLDS := 4000
## ...beyond this distance from its centre.
const SUBURB_DISTANCE_KM := 1.3
const HIGHWAY_REACH_KM := 0.35
## Closeness to existing industry (the land value factor, 0–1) that makes
## a site industrial.
const INDUSTRY_NEAR := 0.6
## How far organic corners move (km), and how often they bend (per km).
const WARP_KM := 0.03
const WARP_FREQUENCY := 6.0
## Bending fades in over this distance (km) from the district's edge.
const WARP_TAPER_KM := 0.15
## A block shallower than this (km; area over its longest side) cannot hold
## a row of lots (real lots are 30–38 m deep): it joins its neighbour, so a
## district's last row reaches the road or district next to it.
const MIN_BLOCK_DEPTH_KM := 0.032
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
static func shape(layout, pattern: String, fixed: Dictionary, seed_value: int, warp_km: float = WARP_KM, frequency: float = WARP_FREQUENCY) -> void:
	merge_slivers(layout)
	# Grid cities keep their streets straight and square; only streets
	# climbing a steep hill bend (San Francisco's Twin Peaks), and they meet
	# the district's edge square, so neighbouring grids line up.
	if pattern == ORGANIC:
		_warp(layout, fixed, seed_value, warp_km, frequency)


## Blocks too shallow for a row of lots become green (a placed district's
## wedges along a slanted side), so the streets beside them stay.
static func green_slivers(layout) -> void:
	for block in layout.blocks:
		if not block.get("park", false) and _depth(block["polygon"]) < MIN_BLOCK_DEPTH_KM:
			block["park"] = true


## Joins blocks too shallow for a row of lots (slivers where the chart meets
## a slanted road or district edge) to the neighbour they share the longest
## local street with; that street is left out.
static func merge_slivers(layout) -> void:
	var edge_of: Dictionary = {}
	for edge_id in range(layout.edges.size()):
		var edge: Vector2 = layout.edges[edge_id]
		edge_of[_pair(int(edge.x), int(edge.y))] = edge_id
	var gone: Dictionary = {}
	for index in range(layout.blocks.size()):
		var block: Dictionary = layout.blocks[index]
		if gone.has(index) or block.get("park", false) or _depth(block["polygon"]) >= MIN_BLOCK_DEPTH_KM:
			continue
		var best := -1
		var best_edges: Array = []
		var best_length := 0.0
		for other in range(layout.blocks.size()):
			if other == index or gone.has(other) or layout.blocks[other].get("park", false):
				continue
			var shared: Array = _shared_edges(layout, block, layout.blocks[other], edge_of)
			if shared.is_empty():
				continue
			var length := 0.0
			var collector := false
			for edge_id in shared:
				length += float(layout.lengths[edge_id])
				collector = collector or layout.classes[edge_id] != Roads.LOCAL
			if not collector and length > best_length:
				best = other
				best_edges = shared
				best_length = length
		if best < 0:
			continue
		var joined: Array = Geometry2D.merge_polygons(block["polygon"], layout.blocks[best]["polygon"]).filter(func(part): return not Geometry2D.is_polygon_clockwise(part))
		if joined.size() != 1:
			continue
		var nodes := PackedInt32Array()
		var candidates: PackedInt32Array = block["nodes"] + layout.blocks[best]["nodes"]
		for point in joined[0]:
			var match_id := -1
			for node_id in candidates:
				if layout.nodes[node_id].distance_to(point) < 0.0005:
					match_id = node_id
					break
			if match_id < 0:
				nodes = PackedInt32Array()
				break
			if nodes.is_empty() or nodes[nodes.size() - 1] != match_id:
				nodes.append(match_id)
		if nodes.size() < 3:
			continue
		var target: Dictionary = layout.blocks[best]
		var polygon := PackedVector2Array()
		for node_id in nodes:
			polygon.append(layout.nodes[node_id])
		target["polygon"] = polygon
		target["nodes"] = nodes
		target["area_ha"] = Geography.polygon_area(polygon) * 100.0
		for edge_id in best_edges:
			layout.closed_edges[edge_id] = true
		gone[index] = true
	if gone.is_empty():
		return
	var kept: Array = []
	for index in range(layout.blocks.size()):
		if not gone.has(index):
			kept.append(layout.blocks[index])
	layout.blocks = kept


static func _pair(a: int, b: int) -> String:
	return "%d:%d" % [mini(a, b), maxi(a, b)]


## Streets along the boundary two blocks share (consecutive corners of the
## first block that are both corners of the second).
static func _shared_edges(layout, block: Dictionary, other: Dictionary, edge_of: Dictionary) -> Array:
	var theirs: Dictionary = {}
	for node_id in other["nodes"]:
		theirs[int(node_id)] = true
	var result: Array = []
	var ring: PackedInt32Array = block["nodes"]
	for index in range(ring.size()):
		var a: int = ring[index]
		var b: int = ring[(index + 1) % ring.size()]
		if theirs.has(a) and theirs.has(b) and edge_of.has(_pair(a, b)):
			result.append(edge_of[_pair(a, b)])
	return result


## Mean depth of a block: its area over its longest side.
static func _depth(polygon: PackedVector2Array) -> float:
	var longest := 0.0
	for index in range(polygon.size()):
		longest = maxf(longest, polygon[index].distance_to(polygon[(index + 1) % polygon.size()]))
	return Geography.polygon_area(polygon) / maxf(0.001, longest)


## After the layout's access and collectors are in place: looping suburbs
## leave some inner local streets out, as long as every block stays reachable.
static func finish(layout, pattern: String, seed_value: int) -> void:
	if pattern == LOOPS:
		_cul_de_sacs(layout, seed_value)


static func _warp(layout, fixed: Dictionary, seed_value: int, amount_km: float, frequency: float) -> void:
	var noise := FastNoiseLite.new()
	noise.seed = seed_value
	noise.frequency = frequency
	for node_id in range(layout.nodes.size()):
		if fixed.has(node_id):
			continue
		var point: Vector2 = layout.nodes[node_id]
		if not Geometry2D.is_point_in_polygon(point, layout.polygon):
			continue
		# Corners near the district's edge hardly move: streets meet the
		# edge square, as the grid next door does.
		var edge_km := INF
		for index in range(layout.polygon.size()):
			edge_km = minf(edge_km, point.distance_to(Geometry2D.get_closest_point_to_segment(point, layout.polygon[index], layout.polygon[(index + 1) % layout.polygon.size()])))
		var taper: float = smoothstep(0.0, WARP_TAPER_KM, edge_km)
		var offset := Vector2(noise.get_noise_2d(point.x, point.y), noise.get_noise_2d(point.x + 31.7, point.y - 12.3)) * amount_km * taper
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
