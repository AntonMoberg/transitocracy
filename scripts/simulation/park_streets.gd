extends RefCounted
## Park interiors retire local streets; perimeter and network roads stay open.
const Geography = preload("res://scripts/simulation/state_geography.gd")
const Ops = preload("res://scripts/simulation/street_layout_ops.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const Paths = preload("res://scripts/simulation/street_paths.gd")
const CLOSURE = "Municipal park"
const CELL_KM = 0.1


static func index_blocks(layouts: Array, phases: Array, overrides: Dictionary = {}, ids: Array = []) -> Dictionary:
	var index: Dictionary = {}
	for i in range(layouts.size()):
		var layout = layouts[i]
		for block_id in range(layout.blocks.size()):
			var block: Dictionary = layout.blocks[block_id]
			var municipal: bool = block.get("park_kind", "") == "Municipal"
			if not ids.is_empty(): municipal = overrides.get(Vector2i(ids[i], block_id), municipal)
			if not municipal or block.get("demolished", false) or int(block.phase) > phases[i]: continue
			var record := {"polygon": block.polygon, "bounds": Geography._bounds(block.polygon)}
			var first := Vector2i((record.bounds.position / CELL_KM).floor())
			var last := Vector2i((record.bounds.end / CELL_KM).floor())
			for y in range(first.y, last.y + 1):
				for x in range(first.x, last.x + 1):
					var key := Vector2i(x, y)
					if not index.has(key): index[key] = []
					index[key].append(record)
	return index


static func _inside(index: Dictionary, point: Vector2) -> bool:
	for record in index.get(Vector2i((point / CELL_KM).floor()), []):
		if record.bounds.has_point(point) and Geometry2D.is_point_in_polygon(point, record.polygon): return true
	return false


static func _interior(index: Dictionary, path: PackedVector2Array) -> bool:
	for i in range(1, path.size()):
		var delta: Vector2 = path[i] - path[i - 1]
		var steps: int = maxi(1, ceili(delta.length() / .025))
		var normal: Vector2 = delta.normalized().orthogonal() * .002
		for step in range(steps):
			var point: Vector2 = path[i - 1].lerp(path[i], (step + .5) / steps)
			if not _inside(index, point + normal) or not _inside(index, point - normal): return false
	return path.size() >= 2


static func plan(layout, index: Dictionary, phase: int = 3, overrides: Dictionary = {}, neighborhood_id: int = -1, protected: Dictionary = {}) -> Dictionary:
	var candidates: Dictionary = {}
	var enabled := PackedByteArray()
	var costs := PackedFloat32Array()
	var portals: PackedInt32Array = layout.arterial_nodes.duplicate()
	enabled.resize(layout.edges.size())
	for id in range(layout.edges.size()):
		var available: bool = layout.phases[id] <= phase and (not layout.closed_edges.has(id) or _park_closed(layout, id))
		enabled[id] = int(available)
		var edge: Vector2 = layout.edges[id]
		if available and layout.classes[id] == Roads.COLLECTOR:
			for node in [int(edge.x), int(edge.y)]:
				if not portals.has(node): portals.append(node)
		if available and layout.classes[id] == Roads.LOCAL and not layout.grade_separated_edges.has(id) and not protected.has(id) and _interior(index, Ops._layout_edge_path(layout, id)):
			candidates[id] = true
		costs.append(float(layout.lengths[id]) + (100.0 if candidates.has(id) else 0.0))
	# Keep only the few interior links needed by surrounding developed blocks.
	# The high retirement penalty prefers a perimeter/collector route first.
	if not candidates.is_empty():
		var adjacency: Array = Paths.adjacency(layout.nodes.size(), layout.edges, enabled)
		if portals.is_empty():
			for node in range(adjacency.size()):
				if not adjacency[node].is_empty(): portals.append(node); break
		var tree := Paths.tree(adjacency, costs, portals)
		for block_id in range(layout.blocks.size()):
			var block: Dictionary = layout.blocks[block_id]
			var park: bool = overrides.get(Vector2i(neighborhood_id, block_id), block.park)
			if park or block.get("demolished", false) or int(block.phase) > phase: continue
			for node in block.get("nodes", PackedInt32Array()):
				for step in Paths.path(tree, node, layout.edges): candidates.erase(step.x)
	var close := PackedInt32Array()
	var reopen := PackedInt32Array()
	for id in candidates:
		if not _park_closed(layout, id): close.append(id)
	for id in layout.closed_edges:
		if _park_closed(layout, id) and not candidates.has(id): reopen.append(id)
	return {"close": close, "reopen": reopen}


static func apply_layout(layout, change: Dictionary) -> void:
	for id in change.reopen:
		if not _park_closed(layout, id): continue
		layout.closed_edges.erase(id)
		_budget(layout, id, 1)
	for id in change.close:
		if layout.closed_edges.has(id): continue
		layout.closed_edges[id] = CLOSURE
		_budget(layout, id, -1)


static func _park_closed(layout, id: int) -> bool:
	# Other closure reasons use booleans; GDScript forbids bool/string equality.
	return str(layout.closed_edges.get(id, "")) == CLOSURE


static func _budget(layout, id: int, direction: int) -> void:
	var phase: int = layout.phases[id] - 1
	if phase < 0: return
	layout.phase_costs[phase] += direction * roundi(layout.lengths[id] * Roads.construction_cost(layout.classes[id]))
	layout.phase_upkeep[phase] += direction * layout.lengths[id] * Roads.upkeep(layout.classes[id])


static func plan_region(region, neighborhood_ids: Array, overrides: Dictionary = {}) -> Array[Dictionary]:
	var cities: Dictionary = {}
	var extents: Array[Rect2] = []
	for id in neighborhood_ids:
		var n = region.neighborhoods[id]
		# A starting district whose streets could not be laid out has no layout.
		if n.street_layout == null: continue
		cities[n.city_id] = true
		extents.append(n.street_layout.bounds.grow(.01))
	if extents.is_empty(): return []
	var layouts: Array = []
	var phases: Array = []
	var ids: Array = []
	for n in region.neighborhoods:
		if not cities.has(n.city_id) or n.street_layout == null or n.development_plan == null: continue
		layouts.append(n.street_layout); phases.append(n.development_plan.completed_phase); ids.append(n.id)
	var index := index_blocks(layouts, phases, overrides, ids)
	var network_pairs: Dictionary = {}
	var network_nodes: Dictionary = {}
	for road in region.road_links:
		if road.road_class != Roads.LOCAL: continue
		network_pairs[Vector2i(mini(road.from_node_id, road.to_node_id), maxi(road.from_node_id, road.to_node_id))] = true
		for id in [road.from_node_id, road.to_node_id]:
			var point: Vector2 = region.road_nodes[id].position_km
			var key := Vector2i((point / .005).floor())
			if not network_nodes.has(key): network_nodes[key] = {}
			network_nodes[key][id] = point
	var result: Array[Dictionary] = []
	for i in range(layouts.size()):
		var layout = layouts[i]
		if not extents.any(func(rect): return rect.intersects(layout.bounds)): continue
		var n = region.neighborhoods[ids[i]]
		# A simulated local connector is an established through route too.
		# Retiring ordinary lightweight streets must not hide a routing link.
		var protected: Dictionary = {}
		for id in range(layout.edges.size()):
			if layout.classes[id] != Roads.LOCAL: continue
			var edge: Vector2 = layout.edges[id]
			var a: int = n.development_plan.core_node_ids.get(int(edge.x), -1)
			var b: int = n.development_plan.core_node_ids.get(int(edge.y), -1)
			if a < 0: a = _network_node(network_nodes, layout.nodes[int(edge.x)])
			if b < 0: b = _network_node(network_nodes, layout.nodes[int(edge.y)])
			if network_pairs.has(Vector2i(mini(a, b), maxi(a, b))): protected[id] = true
		var change := plan(layout, index, phases[i], overrides, ids[i], protected)
		change["neighborhood_id"] = ids[i]
		result.append(change)
	return result


static func _network_node(index: Dictionary, point: Vector2) -> int:
	if index.is_empty(): return -1
	var key := Vector2i((point / .005).floor())
	for y in range(-1, 2):
		for x in range(-1, 2):
			var nearby: Dictionary = index.get(key + Vector2i(x, y), {})
			for id in nearby:
				if nearby[id].distance_to(point) < .002: return id
	return -1


static func apply_region(region, neighborhood_ids: Array) -> Array[int]:
	var changed: Array[int] = []
	for change in plan_region(region, neighborhood_ids):
		if change.close.is_empty() and change.reopen.is_empty(): continue
		var n = region.neighborhoods[change.neighborhood_id]
		n.street_layout = n.street_layout.copy()
		apply_layout(n.street_layout, change)
		changed.append(n.id)
	return changed
