extends RefCounted
## Growth steps (docs/organic_growth_plan.md, G1). A district's street layout
## is planned whole, but it is built a few blocks at a time: blocks open in
## the order of their street distance from where the district meets the
## road network (its frontage), so streets push inward from the road as the
## town grows. Each step is one construction phase of the district's plan.
##
## A street opens with the first block it serves, so every opened block is
## reachable over streets that opened before or with it.

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const LandValue = preload("res://scripts/simulation/land_value.gd")
const StreetLayoutOps = preload("res://scripts/simulation/street_layout_ops.gd")

## A block worth 10 more land value points (0–100) goes first over one this
## many km nearer by street.
const VALUE_KM_PER_10_POINTS := 0.2

## Blocks per step: a district grows in about this many steps.
const TARGET_STEPS := 12
const MIN_STEP_BLOCKS := 3


## Assigns phases to the layout's blocks and edges and recomputes the cost
## and upkeep per phase. `score` (optional) maps a block to a bonus in km of
## street distance: land value (G2) lets better blocks go first.
## Steps up to `fixed_phase` are open already: their blocks and streets keep
## their step, and the front continues from them.
static func assign(layout, score: Callable = Callable(), fixed_phase: int = 0) -> void:
	if layout.blocks.is_empty() or layout.edges.is_empty():
		return
	var distance: Dictionary = node_distances(layout)
	var keys: Array = []
	for block_id in range(layout.blocks.size()):
		var block: Dictionary = layout.blocks[block_id]
		var nearest := INF
		for node_id in block["nodes"]:
			nearest = minf(nearest, float(distance.get(int(node_id), INF)))
		if nearest == INF:
			nearest = 1000.0 # unreachable blocks go last
		var bonus: float = float(score.call(block)) if score.is_valid() else 0.0
		keys.append(nearest - bonus)
	# The front: the next block is the best one touching a street corner that
	# is already open (or the frontage), so every step joins what is built.
	var open_nodes: Dictionary = {}
	for node_id in layout.arterial_nodes:
		open_nodes[int(node_id)] = true
	var order: Array = []
	var taken: Dictionary = {}
	var fixed_blocks := 0
	if fixed_phase > 0:
		for block_id in range(layout.blocks.size()):
			if int(layout.blocks[block_id].get("phase", fixed_phase + 1)) <= fixed_phase:
				taken[block_id] = true
				fixed_blocks += 1
				for node_id in layout.blocks[block_id]["nodes"]:
					open_nodes[int(node_id)] = true
	while order.size() + fixed_blocks < layout.blocks.size():
		var best := -1
		var fallback := -1
		for block_id in range(layout.blocks.size()):
			if taken.has(block_id):
				continue
			if fallback < 0 or keys[block_id] < keys[fallback]:
				fallback = block_id
			var touches := false
			for node_id in layout.blocks[block_id]["nodes"]:
				if open_nodes.has(int(node_id)):
					touches = true
					break
			if touches and (best < 0 or keys[block_id] < keys[best] or (is_equal_approx(keys[block_id], keys[best]) and block_id < best)):
				best = block_id
		if best < 0:
			best = fallback # a block cut off from the front (behind water)
		taken[best] = true
		order.append([keys[best], best])
		for node_id in layout.blocks[best]["nodes"]:
			open_nodes[int(node_id)] = true
	var per_step: int = maxi(MIN_STEP_BLOCKS, ceili(float(layout.blocks.size()) / float(TARGET_STEPS)))
	var block_phase: Dictionary = {}
	for block_id in taken:
		if fixed_phase > 0 and int(layout.blocks[block_id]["phase"]) <= fixed_phase and not order.any(func(entry): return entry[1] == block_id):
			block_phase[block_id] = int(layout.blocks[block_id]["phase"])
	for rank in range(order.size()):
		var block_id: int = order[rank][1]
		var phase: int = fixed_phase + 1 + rank / per_step
		layout.blocks[block_id]["phase"] = phase
		block_phase[block_id] = phase
	var steps: int = fixed_phase + (1 + (order.size() - 1) / per_step if not order.is_empty() else 0)
	steps = maxi(steps, 1)
	# A street opens with the first block that touches it (by its corners).
	var node_phase: Dictionary = {}
	for block_id in block_phase:
		for node_id in layout.blocks[block_id]["nodes"]:
			node_phase[int(node_id)] = mini(int(node_phase.get(int(node_id), steps)), int(block_phase[block_id]))
	layout.phase_costs = PackedInt64Array()
	layout.phase_upkeep = PackedFloat64Array()
	layout.phase_costs.resize(steps)
	layout.phase_upkeep.resize(steps)
	for edge_id in range(layout.edges.size()):
		if fixed_phase > 0 and layout.phases[edge_id] <= fixed_phase:
			if not layout.closed_edges.has(edge_id):
				layout.phase_costs[layout.phases[edge_id] - 1] += roundi(layout.lengths[edge_id] * Roads.construction_cost(layout.classes[edge_id]))
				layout.phase_upkeep[layout.phases[edge_id] - 1] += layout.lengths[edge_id] * Roads.upkeep(layout.classes[edge_id])
			continue
		var edge: Vector2 = layout.edges[edge_id]
		var first: int = int(node_phase.get(int(edge.x), steps))
		var last: int = int(node_phase.get(int(edge.y), steps))
		# Both ends must be open for the street to be useful; a street running
		# out from an open corner into later land waits for the later step.
		var phase: int = maxi(first, last)
		# Streets reaching the frontage open with the blocks behind them.
		if layout.arterial_nodes.has(int(edge.x)):
			phase = last
		elif layout.arterial_nodes.has(int(edge.y)):
			phase = first
		layout.phases[edge_id] = clampi(phase, fixed_phase + 1, steps)
		if layout.closed_edges.has(edge_id):
			continue
		layout.phase_costs[layout.phases[edge_id] - 1] += roundi(layout.lengths[edge_id] * Roads.construction_cost(layout.classes[edge_id]))
		layout.phase_upkeep[layout.phases[edge_id] - 1] += layout.lengths[edge_id] * Roads.upkeep(layout.classes[edge_id])


## Re-ranks a growing district's unopened steps by today's land value, so a
## new stop or road pulls the front towards it. Open steps stay as they are;
## the collector paths of unopened steps are rebuilt and the link records of
## open ones kept. Call only between steps (nothing under construction).
static func rerank(region, neighborhood) -> bool:
	var layout = neighborhood.street_layout
	var plan = neighborhood.development_plan
	if layout == null or plan == null or plan.constructing_phase > 0 or plan.completed_phase < 1:
		return false
	if layout.phase_count() - plan.completed_phase < 2:
		return false
	var city_id: int = neighborhood.city_id
	var before: Array = []
	for block in layout.blocks:
		before.append(int(block["phase"]))
	assign(layout, func(block): return block_bonus(region, city_id, block), plan.completed_phase)
	var changed := false
	for block_id in range(layout.blocks.size()):
		if int(layout.blocks[block_id]["phase"]) != before[block_id]:
			changed = true
			break
	if not changed:
		return false
	# Collector paths: keep open ones (and their links), rebuild the rest.
	var old_paths: Array = layout.core_paths
	var old_links: Dictionary = plan.core_link_ids
	layout.core_paths = []
	StreetLayoutOps._build_core_paths(layout)
	var by_edges: Dictionary = {}
	for index in range(old_paths.size()):
		var key: Array = Array(old_paths[index]["edges"])
		key.sort()
		by_edges[key] = index
	var links: Dictionary = {}
	for index in range(layout.core_paths.size()):
		var key: Array = Array(layout.core_paths[index]["edges"])
		key.sort()
		var old: int = int(by_edges.get(key, -1))
		if old >= 0:
			for field in old_paths[old]:
				if not layout.core_paths[index].has(field):
					layout.core_paths[index][field] = old_paths[old][field]
			if old_links.has(old):
				links[index] = old_links[old]
	plan.core_link_ids = links
	preload("res://scripts/simulation/building_inventory.gd").refresh_planned_phases(neighborhood)
	return true


## Land value as a head start in km of street distance.
static func block_bonus(region, city_id: int, block: Dictionary) -> float:
	if block.get("park", false):
		return 0.0
	var worth: float = LandValue.polygon_value(region, city_id, block["polygon"], "Residential")
	return (worth - 50.0) / 10.0 * VALUE_KM_PER_10_POINTS


## Street distance (km) from the frontage to every node of the layout.
static func node_distances(layout) -> Dictionary:
	var neighbours: Dictionary = {}
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id):
			continue
		var edge: Vector2 = layout.edges[edge_id]
		for pair in [[int(edge.x), int(edge.y)], [int(edge.y), int(edge.x)]]:
			if not neighbours.has(pair[0]):
				neighbours[pair[0]] = []
			neighbours[pair[0]].append([pair[1], layout.lengths[edge_id]])
	var distance: Dictionary = {}
	var frontier: Array = []
	for node_id in layout.arterial_nodes:
		distance[int(node_id)] = 0.0
		frontier.append(int(node_id))
	if frontier.is_empty() and not layout.nodes.is_empty():
		distance[0] = 0.0
		frontier.append(0)
	# Small graphs (a few hundred nodes): a plain Dijkstra over a list.
	while not frontier.is_empty():
		var best := 0
		for index in range(1, frontier.size()):
			if float(distance[frontier[index]]) < float(distance[frontier[best]]):
				best = index
		var current: int = frontier[best]
		frontier.remove_at(best)
		for next in neighbours.get(current, []):
			var candidate: float = float(distance[current]) + float(next[1])
			if candidate < float(distance.get(next[0], INF)):
				if not distance.has(next[0]):
					frontier.append(next[0])
				distance[next[0]] = candidate
	return distance
