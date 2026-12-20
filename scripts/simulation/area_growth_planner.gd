extends RefCounted
## Turns development areas (land enclosed by the road network) into district
## proposals. A large area is split into pieces on its street chart, so each
## piece is about one district; pieces that can reach a road come first.
##
## The chart is the city's own street grid when the area's main frontage runs
## along it, so infill continues the existing streets. Otherwise the grid turns
## to follow that frontage road.

const Areas = preload("res://scripts/simulation/development_areas.gd")
const CityPlan = preload("res://scripts/simulation/city_street_plan.gd")
const Layout = preload("res://scripts/simulation/street_layout.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")
const StreetLayoutOps = preload("res://scripts/simulation/street_layout_ops.gd")
const GridFamily = preload("res://scripts/simulation/grid_family_layout.gd")
const UrbanGraph = preload("res://scripts/simulation/urban_street_graph.gd")
const DirectionField = preload("res://scripts/simulation/street_direction_field.gd")
const BorderSeams = preload("res://scripts/simulation/city_border_seams.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const GrowthSteps = preload("res://scripts/simulation/growth_steps.gd")
const StreetPatterns = preload("res://scripts/simulation/street_patterns.gd")

## A piece spans this many chart columns and rows.
const PIECE_COLUMNS = 8
const PIECE_ROWS = 12
## Pieces smaller than this share of a full piece join a neighbouring piece.
const SLIVER_SHARE = 0.3
## Tiles reaching within this distance (km) of the town centre are mostly
## quartered, within INNER_KM often halved.
const DOWNTOWN_KM = 0.6
const INNER_KM = 1.6
## Frontage within this angle of the city grid keeps the city grid.
const CITY_GRID_ANGLE = 0.1396 # 8 degrees
const MAX_PROPOSALS_PER_CITY = 4
const MIN_DEVELOPABLE_BLOCKS = 4
const MIN_OPEN_STREET_SHARE = 0.6


static func proposals(region, city_filter: Array[int] = []) -> Array[Dictionary]:
	var cities: Array[int] = city_filter.duplicate()
	if cities.is_empty():
		for city_id in range(region.cities.size()):
			cities.append(city_id)
	var rooted: PackedByteArray = RoadGraph.nodes_connected_to_start(region)
	var result: Array[Dictionary] = []
	for city_id in cities:
		result.append_array(_city_proposals(region, city_id, rooted))
	result.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if not is_equal_approx(float(a["priority"]), float(b["priority"])):
			return float(a["priority"]) > float(b["priority"])
		return String(a["layout"].key) < String(b["layout"].key))
	return result


## Proposals are cached per city while its areas and policy
## are unchanged. Callers get their own copy of each layout.
static func _city_proposals(region, city_id: int, rooted: PackedByteArray) -> Array[Dictionary]:
	var guides: Array = [Areas.stamp(region, city_id), region.cities[city_id].get("urban_policy", {})]
	var current: int = hash(guides)
	var cache_key := "proposals:%d" % city_id
	var cached = region.development_area_cache.get(cache_key)
	if not (cached is Dictionary and int(cached["stamp"]) == current):
		cached = {"stamp": current, "proposals": _plan_city(region, city_id, rooted)}
		region.development_area_cache[cache_key] = cached
	var result: Array[Dictionary] = []
	for proposal in cached["proposals"]:
		var copy: Dictionary = proposal.duplicate()
		copy["layout"] = proposal["layout"].copy()
		result.append(copy)
	return result


static func _plan_city(region, city_id: int, rooted: PackedByteArray) -> Array[Dictionary]:
	var ranked: Array[Dictionary] = []
	var keys: Dictionary = {}
	for area in Areas.compute(region, city_id):
		if not area["qualifies"]:
			continue
		var chart: Dictionary = area_chart(region, city_id, area)
		# Pieces are whole tiles; split() can quarter them near the centre
		# (pass the town centre) once districts are set by the player.
		for piece in split(area, chart):
			# Pieces of two areas (a strip beside a road and the land past it)
			# can share a chart tile. Areas come largest first, so the larger
			# one keeps the plain key.
			var base: String = piece["key"]
			var repeat := 1
			while keys.has(piece["key"]):
				piece["key"] = "%s:%d" % [base, repeat]
				repeat += 1
			keys[piece["key"]] = true
			piece["priority"] = _priority(region, city_id, piece)
			ranked.append(piece)
	ranked.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if not is_equal_approx(float(a["priority"]), float(b["priority"])):
			return float(a["priority"]) > float(b["priority"])
		return String(a["key"]) < String(b["key"]))
	var result: Array[Dictionary] = []
	for piece in ranked:
		var generated: Dictionary = make_layout(region, city_id, piece)
		var layout = generated["layout"]
		var frontage_id: int = int(generated["frontage_id"])
		if frontage_id < 0 or layout.core_paths.is_empty():
			continue
		var developable := 0
		for block in layout.blocks:
			if not block["park"]:
				developable += 1
		if developable < MIN_DEVELOPABLE_BLOCKS:
			continue
		# Water clipping closes streets that cannot reach the access road
		# (across a river or behind a lake). A piece left mostly closed is
		# not a usable district.
		if float(layout.edges.size() - layout.closed_edges.size()) < float(layout.edges.size()) * MIN_OPEN_STREET_SHARE:
			continue
		# A sliver between districts whose streets are nearly all its
		# neighbours' (shared border streets) has no street network of its
		# own to reach its blocks by.
		if layout.edges.size() - layout.closed_edges.size() < developable:
			continue
		var link_index: int = RoadGraph.link_index(region, frontage_id)
		if link_index < 0 or rooted[region.road_links[link_index].from_node_id] == 0 or rooted[region.road_links[link_index].to_node_id] == 0:
			continue
		result.append({"layout": layout, "frontage_id": frontage_id, "priority": piece["priority"], "piece": piece})
		if result.size() >= MAX_PROPOSALS_PER_CITY:
			break
	return result


## The street chart for an area: the city grid when the frontage road runs
## along it, otherwise a grid turned to the frontage and anchored on it.
static func area_chart(region, city_id: int, area: Dictionary) -> Dictionary:
	var plan: Dictionary = CityPlan.guide(region, city_id, Vector2.ZERO)
	var frontage: Dictionary = area.get("frontage", {})
	if frontage.is_empty():
		return plan
	var road: Vector2 = (frontage["last"] - frontage["first"]).normalized()
	var axis: Vector2 = plan["axis"]
	var angle: float = absf(fposmod(road.angle() - axis.angle() + PI * 0.25, PI * 0.5) - PI * 0.25)
	if angle <= CITY_GRID_ANGLE:
		return plan
	# Point the chart's columns along the frontage, keeping the city's longer
	# spacing along the road. Quantize so the same frontage gives the same key.
	var turned: float = snappedf(fposmod(road.angle(), PI), deg_to_rad(0.5))
	var origin: Vector2 = Vector2(snappedf(frontage["first"].x, 0.01), snappedf(frontage["first"].y, 0.01))
	origin = Geometry2D.get_closest_point_to_segment_uncapped(origin, frontage["first"], frontage["last"])
	var long_spacing: float = maxf(plan["column_spacing"], plan["row_spacing"])
	var short_spacing: float = minf(plan["column_spacing"], plan["row_spacing"])
	return {
		"axis": Vector2.from_angle(turned),
		"origin": origin,
		"column_spacing": long_spacing,
		"row_spacing": short_spacing,
		"key": "area-chart:%d:%d:%d:%d" % [city_id, roundi(rad_to_deg(turned) * 2.0), roundi(origin.x * 100.0), roundi(origin.y * 100.0)],
	}


## Split an area into chart-aligned pieces of about one district. Slivers
## join the neighbouring piece they share the longest edge with.
static func split(area: Dictionary, chart: Dictionary, center: Vector2 = Vector2.INF) -> Array[Dictionary]:
	var polygon: PackedVector2Array = area["polygon"]
	var axis: Vector2 = chart["axis"]
	var normal: Vector2 = axis.orthogonal()
	var origin: Vector2 = chart["origin"]
	var tile_x: float = float(chart["column_spacing"]) * PIECE_COLUMNS
	var tile_y: float = float(chart["row_spacing"]) * PIECE_ROWS
	var low := Vector2(INF, INF)
	var high := Vector2(-INF, -INF)
	for point in polygon:
		var local := Vector2((point - origin).dot(axis) / tile_x, (point - origin).dot(normal) / tile_y)
		low = low.min(local)
		high = high.max(local)
	var chart_key: String = str(chart.get("key", chart.get("plan_key", "city")))
	var pieces: Array[Dictionary] = []
	for ty in range(floori(low.y), ceili(high.y)):
		for tx in range(floori(low.x), ceili(high.x)):
			var corner: Vector2 = origin + axis * (tx * tile_x) + normal * (ty * tile_y)
			# The tile's nearest point to the centre: a long tile reaching
			# downtown is cut up too.
			var nearest: Vector2 = corner
			if center != Vector2.INF:
				var local := Vector2(clampf((center - corner).dot(axis), 0.0, tile_x), clampf((center - corner).dot(normal), 0.0, tile_y))
				nearest = corner + axis * local.x + normal * local.y
			var cuts: Vector2i = _tile_cuts(nearest, center, chart_key, Vector2i(tx, ty), tile_x >= tile_y)
			var part_index := 0
			for sy in range(cuts.y):
				for sx in range(cuts.x):
					var sub_x: float = tile_x / float(cuts.x)
					var sub_y: float = tile_y / float(cuts.y)
					var base: Vector2 = corner + axis * (sx * sub_x) + normal * (sy * sub_y)
					var tile := PackedVector2Array([base, base + axis * sub_x, base + axis * sub_x + normal * sub_y, base + normal * sub_y])
					for part in Geometry2D.intersect_polygons(polygon, tile):
						if part.size() < 3 or Geometry2D.is_polygon_clockwise(part) != Geometry2D.is_polygon_clockwise(polygon):
							continue
						var area_km2: float = Geography.polygon_area(part)
						if area_km2 < 0.002:
							continue
						pieces.append({"polygon": part, "area_km2": area_km2, "tile": Vector2i(tx, ty), "part": part_index, "full_km2": sub_x * sub_y})
						part_index += 1
	var merged := true
	while merged:
		merged = false
		for index in range(pieces.size()):
			if float(pieces[index]["area_km2"]) >= float(pieces[index]["full_km2"]) * SLIVER_SHARE:
				continue
			var best := -1
			var best_polygon := PackedVector2Array()
			var best_area := -1.0
			for other in range(pieces.size()):
				if other == index:
					continue
				var joined: Array[PackedVector2Array] = Geometry2D.merge_polygons(pieces[index]["polygon"], pieces[other]["polygon"])
				if joined.size() != 1:
					continue
				var size: float = float(pieces[other]["area_km2"])
				if best < 0 or size < best_area:
					best = other
					best_polygon = joined[0]
					best_area = size
			if best < 0:
				continue
			pieces[best]["polygon"] = best_polygon
			pieces[best]["area_km2"] = Geography.polygon_area(best_polygon)
			pieces.remove_at(index)
			merged = true
			break
	var result: Array[Dictionary] = []
	for piece in pieces:
		piece["polygon"] = Areas._without_repeats(piece["polygon"])
		if float(piece["area_km2"]) < Areas.MIN_AREA_KM2 or piece["polygon"].size() < 3:
			continue
		piece["chart"] = chart
		piece["area_key"] = area["key"]
		piece["key"] = "infill:%d:%s:%d:%d:%d" % [int(area["city_id"]), chart_key, piece["tile"].x, piece["tile"].y, piece["part"]]
		result.append(piece)
	return result


## How a tile is cut into districts (columns, rows): near the town centre
## mostly into quarters, so policies can be set street by street downtown;
## further out more often in halves or whole. Varies tile by tile.
static func _tile_cuts(nearest: Vector2, center: Vector2, chart_key: String, tile: Vector2i, wide: bool) -> Vector2i:
	if center == Vector2.INF:
		return Vector2i.ONE
	var distance: float = nearest.distance_to(center)
	var roll: float = float(posmod(hash("%s:%d:%d:cuts" % [chart_key, tile.x, tile.y]), 1000)) / 1000.0
	var half := Vector2i(2, 1) if wide else Vector2i(1, 2)
	if distance < DOWNTOWN_KM:
		return Vector2i(2, 2) if roll < 0.75 else half
	if distance < INNER_KM:
		return Vector2i(2, 2) if roll < 0.2 else (half if roll < 0.75 else Vector2i.ONE)
	return half if roll < 0.35 else Vector2i.ONE


static func _priority(region, city_id: int, piece: Dictionary) -> float:
	var polygon: PackedVector2Array = piece["polygon"]
	var center: Vector2 = Geography._bounds(polygon).get_center()
	var distance: float = center.distance_to(region.cities[city_id]["center_km"])
	var policy: Dictionary = region.cities[city_id].get("urban_policy", {})
	var focus: int = int(policy.get("growth_focus", 0))
	return -distance * (0.8 if focus == 1 else 0.2)


## Lay out streets and blocks for one piece. Returns {layout, frontage_id};
## frontage_id is -1 when no established road can serve it.
static func make_layout(region, city_id: int, piece: Dictionary, variant: int = 0) -> Dictionary:
	var chart: Dictionary = piece["chart"]
	var layout = Layout.new()
	layout.key = piece["key"]
	layout.city_id = city_id
	layout.polygon = piece["polygon"]
	layout.bounds = Geography._bounds(layout.polygon)
	# The site's pattern from its terrain, the town's era and policies (G6).
	# A placed district (DistrictTemplates) brings its own pattern.
	var pattern: String = piece.get("pattern", StreetPatterns.choose(region, city_id, layout.polygon))
	layout.interior_style = pattern
	if variant == 0:
		variant = int(StreetPatterns.VARIANT[pattern])
	var pattern_seed: int = hash([region.generation_seed, piece["key"]])
	var road_context: Dictionary = DirectionField.city_context(region, city_id, layout.bounds.grow(0.85))
	# A street along the border with a district already there is shared: the
	# new district fronts it and does not build a second one beside it.
	road_context["district_streets"] = district_streets(region, layout.bounds.grow(0.02))
	# A fused placed district (DistrictTemplates) lays each piece on its own chart.
	var filled: Dictionary = GridFamily.fill_pieces(layout, piece["pieces"], variant, road_context, region.generation_seed) if piece.has("pieces") else GridFamily.fill(layout, chart, {"uniform_far": true, "far_chart": chart}, variant, road_context, region.generation_seed)
	if layout.blocks.is_empty() or layout.edges.is_empty():
		return {"layout": layout, "frontage_id": -1}
	var fixed: Dictionary = {}
	for key in filled["boundary_nodes"]:
		if filled["node_ids"].has(key):
			fixed[int(filled["node_ids"][key])] = true
	if piece.get("green_slivers", false):
		StreetPatterns.green_slivers(layout)
	StreetPatterns.shape(layout, pattern, fixed, pattern_seed, float(piece.get("warp_km", StreetPatterns.WARP_KM)), float(piece.get("warp_frequency", StreetPatterns.WARP_FREQUENCY)))
	var access: Dictionary = UrbanGraph._find_access(region, layout, filled["node_ids"], filled["boundary_nodes"], 0.25)
	var frontage_id: int = int(access.get("link_id", -1))
	if frontage_id < 0:
		return {"layout": layout, "frontage_id": -1}
	for local_id in access.get("node_ids", []):
		layout.arterial_nodes.append(local_id)
	UrbanGraph._connect_access_to_collectors(layout, int(access["near_id"]))
	if access.has("connector_point"):
		var anchor_id: int = layout.nodes.size()
		layout.nodes.append(access["connector_point"])
		layout.arterial_nodes.append(anchor_id)
		StreetLayoutOps._append_edge(layout, anchor_id, int(access["near_id"]), "Collector", 1)
	UrbanGraph._connect_local_arterials(region, layout, road_context)
	UrbanGraph._prune_redundant_edges(region, layout)
	UrbanGraph._connect_access_to_collectors(layout, int(access["near_id"]))
	# Collectors that meet an arterial are already on the network.
	var anchored: Dictionary = {}
	for node_id in range(layout.nodes.size()):
		if GridFamily._point_on_arterial(layout.nodes[node_id], road_context):
			anchored[node_id] = true
	_join_collector_fragments(layout, int(access["near_id"]), anchored)
	StreetPatterns.finish(layout, pattern, pattern_seed)
	# Built a few blocks at a time, from the frontage inward (G1).
	GrowthSteps.assign(layout, func(block): return GrowthSteps.block_bonus(region, city_id, block))
	StreetLayoutOps._build_core_paths(layout)
	StreetLayoutOps._mark_canonical_edges(layout)
	BorderSeams.plan(region, layout)
	BorderSeams.finalize(region, layout)
	UrbanGraph._reserve_border_connector_blocks(layout)
	UrbanGraph._apply_terrain(region, layout)
	return {"layout": layout, "frontage_id": frontage_id}


## Clipping the chart to an irregular area can split its collectors into
## fragments that only local streets join. Only collectors reachable from the
## access road open with the district, so upgrade the shortest local path from
## the connected collectors to each other fragment.
static func _join_collector_fragments(layout, access_node: int, anchored: Dictionary = {}) -> void:
	for _attempt in range(32):
		var collector_neighbors: Dictionary = {}
		var local_neighbors: Dictionary = {}
		for edge_id in range(layout.edges.size()):
			if layout.closed_edges.has(edge_id):
				continue
			var edge: Vector2 = layout.edges[edge_id]
			var target: Dictionary = collector_neighbors if layout.classes[edge_id] == "Collector" else local_neighbors
			for pair in [[int(edge.x), int(edge.y)], [int(edge.y), int(edge.x)]]:
				if not target.has(pair[0]):
					target[pair[0]] = []
				target[pair[0]].append({"to": pair[1], "edge": edge_id})
		if collector_neighbors.is_empty():
			return
		# Collectors connected to the access node.
		var start: int = access_node
		if not collector_neighbors.has(start):
			return
		var connected: Dictionary = {start: true}
		var queue: Array[int] = [start]
		for node_id in anchored:
			if collector_neighbors.has(node_id) and not connected.has(node_id):
				connected[node_id] = true
				queue.append(node_id)
		var cursor := 0
		while cursor < queue.size():
			var current: int = queue[cursor]
			cursor += 1
			for next in collector_neighbors.get(current, []):
				if not connected.has(next["to"]):
					connected[next["to"]] = true
					queue.append(next["to"])
		var missing := false
		for node_id in collector_neighbors:
			if not connected.has(node_id):
				missing = true
				break
		if not missing:
			return
		# Shortest local path (by length) from the connected collectors to
		# any collector node outside them.
		var distance: Dictionary = {}
		var previous: Dictionary = {}
		var frontier: Array = []
		for node_id in connected:
			distance[node_id] = 0.0
			frontier.append(node_id)
		var reached := -1
		while not frontier.is_empty():
			var best_index := 0
			for index in range(1, frontier.size()):
				if float(distance[frontier[index]]) < float(distance[frontier[best_index]]):
					best_index = index
			var current: int = frontier[best_index]
			frontier.remove_at(best_index)
			if collector_neighbors.has(current) and not connected.has(current):
				reached = current
				break
			for next in local_neighbors.get(current, []):
				var length: float = layout.lengths[int(next["edge"])]
				var candidate: float = float(distance[current]) + length
				if candidate < float(distance.get(next["to"], INF)):
					distance[next["to"]] = candidate
					previous[next["to"]] = {"from": current, "edge": next["edge"]}
					if not frontier.has(next["to"]):
						frontier.append(next["to"])
		if reached < 0:
			return
		var node: int = reached
		while previous.has(node):
			var step: Dictionary = previous[node]
			var edge_id: int = int(step["edge"])
			var length: float = layout.lengths[edge_id]
			var old_phase: int = layout.phases[edge_id] - 1
			layout.phase_costs[old_phase] -= roundi(length * Roads.construction_cost(Roads.LOCAL))
			layout.phase_upkeep[old_phase] -= length * Roads.upkeep(Roads.LOCAL)
			layout.classes[edge_id] = "Collector"
			layout.phases[edge_id] = 1
			layout.phase_costs[0] += roundi(length * Roads.construction_cost(Roads.COLLECTOR))
			layout.phase_upkeep[0] += length * Roads.upkeep(Roads.COLLECTOR)
			node = int(step["from"])


## Open streets of the districts already laid out near `box`, as
## [first, last, half-width m] segments.
static func district_streets(region, box: Rect2, except_id: int = -1) -> Array:
	var result: Array = []
	for neighborhood in region.neighborhoods:
		var layout = neighborhood.street_layout
		if neighborhood.id == except_id or layout == null or not layout.bounds.grow(0.02).intersects(box):
			continue
		for edge_id in range(layout.edges.size()):
			if layout.closed_edges.has(edge_id):
				continue
			var edge: Vector2 = layout.edges[edge_id]
			var first: Vector2 = layout.nodes[int(edge.x)]
			var last: Vector2 = layout.nodes[int(edge.y)]
			if Rect2(first, Vector2.ZERO).expand(last).grow(0.01).intersects(box):
				result.append([first, last, layout.classes[edge_id], Section.base_edge_section(layout, edge_id)])
	return result
