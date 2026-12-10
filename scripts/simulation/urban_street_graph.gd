extends RefCounted

const CityPlan = preload("res://scripts/simulation/city_street_plan.gd")
const Layout = preload("res://scripts/simulation/street_layout.gd")
const StreetLayoutOps = preload("res://scripts/simulation/street_layout_ops.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")
const Spatial = preload("res://scripts/simulation/street_spatial_index.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const StreetNetwork = preload("res://scripts/simulation/street_network.gd")
const DirectionField = preload("res://scripts/simulation/street_direction_field.gd")
const GridFamily = preload("res://scripts/simulation/grid_family_layout.gd")
const BorderSeams = preload("res://scripts/simulation/city_border_seams.gd")
const RoadTerrain = preload("res://scripts/simulation/road_terrain.gd")

# Absolute city addresses own junctions and blocks. Seeded shared seams
# divide them into connected districts; all designs keep the same perimeter
# roads and through collectors, regardless of approval order.
const COLUMNS = 8
const ROWS = 12


static func _apply_terrain(region, layout) -> void:
	if region.terrain == null:
		return
	var terrain = region.terrain
	if terrain.water_exclusions != null: terrain.water_exclusions.clip_layout(layout)
	preload("res://scripts/simulation/water_streets.gd").apply(layout,terrain)
	var total_slope := 0.0
	var sampled := 0
	for block_id in range(layout.blocks.size()):
		var block: Dictionary = layout.blocks[block_id]
		var polygon: PackedVector2Array = block["polygon"]
		if polygon.size() < 3:
			continue
		var center := Vector2.ZERO
		for vertex in polygon:
			center += vertex
		center /= float(polygon.size())
		total_slope += terrain.slope_at(center)
		sampled += 1
		if terrain.buildable_fraction(polygon, 3) < 0.35:
			block["park"] = true
			block["park_kind"] = "Natural"
			layout.blocks[block_id] = block
	if sampled > 0 and total_slope / float(sampled) >= 0.10:
		layout.interior_style = "Hillside"
	for path in layout.core_paths:
		var terrain_impact: Dictionary = RoadTerrain.preview(region, path["points"], Roads.COLLECTOR, true)
		if terrain_impact.get("ok", false):
			layout.phase_costs[int(path["phase"]) - 1] += int(terrain_impact["cost"])


static func _connect_access_to_collectors(layout, access_node: int) -> void:
	# The closest point on an arterial can be a local-only grid junction. One
	# existing street path must join the phase-one collector graph before the
	# district opens, even when the arterial itself needs no new connector.
	var backbone: Dictionary = {}
	var neighbors: Dictionary = {}
	for edge_id in range(layout.edges.size()):
		var edge: Vector2 = layout.edges[edge_id]
		var first: int = int(edge.x)
		var last: int = int(edge.y)
		if layout.classes[edge_id] == Roads.COLLECTOR:
			backbone[first] = true
			backbone[last] = true
		elif layout.classes[edge_id] == Roads.LOCAL:
			if not neighbors.has(first):
				neighbors[first] = []
			if not neighbors.has(last):
				neighbors[last] = []
			neighbors[first].append({"to": last, "edge": edge_id})
			neighbors[last].append({"to": first, "edge": edge_id})
	if backbone.has(access_node) or backbone.is_empty():
		return
	var queue: Array[int] = [access_node]
	var previous: Dictionary = {access_node: {}}
	var cursor := 0
	var target := -1
	while cursor < queue.size():
		var current: int = queue[cursor]
		cursor += 1
		if backbone.has(current):
			target = current
			break
		for next in neighbors.get(current, []):
			var neighbor: int = next["to"]
			if previous.has(neighbor):
				continue
			previous[neighbor] = {"from": current, "edge": next["edge"]}
			queue.append(neighbor)
	if target < 0:
		var closest := -1
		var nearest := 0.6
		for node_id in backbone:
			var distance: float = layout.nodes[access_node].distance_to(layout.nodes[node_id])
			if distance >= nearest:
				continue
			var inside := true
			for fraction in [0.25, 0.5, 0.75]:
				if not Geometry2D.is_point_in_polygon(layout.nodes[access_node].lerp(layout.nodes[node_id], fraction), layout.polygon):
					inside = false
			if inside:
				closest = node_id
				nearest = distance
		if closest >= 0:
			StreetLayoutOps._append_edge(layout, access_node, closest, Roads.COLLECTOR, 1)
		return
	while target >= 0 and target != access_node:
		var step: Dictionary = previous[target]
		var edge_id: int = step["edge"]
		var length: float = layout.lengths[edge_id]
		var old_phase: int = layout.phases[edge_id] - 1
		layout.phase_costs[old_phase] -= roundi(length * Roads.construction_cost(Roads.LOCAL))
		layout.phase_upkeep[old_phase] -= length * Roads.upkeep(Roads.LOCAL)
		layout.classes[edge_id] = Roads.COLLECTOR
		layout.phases[edge_id] = 1
		layout.phase_costs[0] += roundi(length * Roads.construction_cost(Roads.COLLECTOR))
		layout.phase_upkeep[0] += length * Roads.upkeep(Roads.COLLECTOR)
		target = step["from"]


static func _connect_local_arterials(region, layout, road_context: Dictionary) -> void:
	_split_local_arterial_crossings(region, layout)
	var installed := PackedVector2Array()
	var original_count: int = layout.edges.size()
	for edge_id in range(original_count):
		if layout.classes[edge_id] != Roads.LOCAL:
			continue
		var edge: Vector2 = layout.edges[edge_id]
		for end_id in [int(edge.x), int(edge.y)]:
			var other_id: int = int(edge.y) if end_id == int(edge.x) else int(edge.x)
			var point: Vector2 = layout.nodes[end_id]
			var direction: Vector2 = (point - layout.nodes[other_id]).normalized()
			var best_point := Vector2.ZERO
			var best_distance := 0.17
			# Only a connector carrying the street on straight (within ~10°):
			# one at an angle cuts diagonally across the block beside it.
			for link_index in Spatial.near_links(region, point):
				var link = region.road_links[link_index]
				if link.road_class != Roads.ARTERIAL:
					continue
				var projected: Vector2 = RoadPlanner.closest_point(link.points, point)
				var distance: float = point.distance_to(projected)
				if distance >= best_distance or distance > 0.002 and (projected - point).normalized().dot(direction) < 0.985:
					continue
				best_point = projected
				best_distance = distance
			if best_distance >= 0.17:
				continue
			if best_distance >= 0.002 and not _near_layout_outline(point, layout.polygon, 0.03):
				continue
			var connector_middle: Vector2 = (point + best_point) * 0.5
			if best_distance >= 0.002 and Geometry2D.is_point_in_polygon(connector_middle, layout.polygon) and not _near_layout_outline(connector_middle, layout.polygon, 0.03):
				continue
			if best_distance >= 0.002 and StreetLayoutOps._near_field_arterial(point, best_point, road_context, 0.075):
				continue
			var spaced := true
			for previous in installed:
				if previous.distance_to(best_point) < 0.07:
					spaced = false
					break
			if not spaced:
				continue
			installed.append(best_point)
			if best_distance < 0.002:
				if not layout.arterial_nodes.has(end_id):
					layout.arterial_nodes.append(end_id)
			else:
				var anchor_id: int = layout.nodes.size()
				layout.nodes.append(best_point)
				layout.arterial_nodes.append(anchor_id)
				StreetLayoutOps._append_edge(layout, end_id, anchor_id, Roads.LOCAL, 2)


static func _split_local_arterial_crossings(region, layout) -> void:
	var original_count: int = layout.edges.size()
	for edge_id in range(original_count * 3):
		if edge_id >= layout.edges.size():
			break
		if layout.classes[edge_id] != Roads.LOCAL or layout.edge_paths.has(edge_id):
			continue
		var edge: Vector2 = layout.edges[edge_id]
		var first_id: int = int(edge.x)
		var last_id: int = int(edge.y)
		var first: Vector2 = layout.nodes[first_id]
		var last: Vector2 = layout.nodes[last_id]
		var candidates: Dictionary = {}
		for probe in [first, (first + last) * 0.5, last]:
			for link_index in Spatial.near_links(region, probe):
				candidates[link_index] = true
		var best_hit = null
		var best_score := INF
		for link_index in candidates:
			var link = region.road_links[link_index]
			if link.road_class != Roads.ARTERIAL:
				continue
			for segment in range(1, link.points.size()):
				var road_first: Vector2 = link.points[segment - 1]
				var road_last: Vector2 = link.points[segment]
				if absf((last - first).normalized().cross((road_last - road_first).normalized())) < 0.28:
					continue
				var hit = Geometry2D.segment_intersects_segment(first, last, road_first, road_last)
				if hit == null or hit.distance_to(first) < 0.025 or hit.distance_to(last) < 0.025:
					continue
				var score: float = hit.distance_to((first + last) * 0.5)
				if score < best_score:
					best_score = score
					best_hit = hit
		if best_hit == null:
			continue
		var crossing_id: int = layout.nodes.size()
		layout.nodes.append(best_hit)
		layout.arterial_nodes.append(crossing_id)
		layout.canonical_nodes[crossing_id] = "%d:arterial-cross:%d:%d" % [layout.city_id, roundi(best_hit.x * 1000.0), roundi(best_hit.y * 1000.0)]
		var old_length: float = layout.lengths[edge_id]
		var first_length: float = first.distance_to(best_hit)
		var last_length: float = best_hit.distance_to(last)
		var phase: int = layout.phases[edge_id]
		layout.edges[edge_id] = Vector2(first_id, crossing_id)
		layout.lengths[edge_id] = first_length
		layout.edges.append(Vector2(crossing_id, last_id))
		layout.classes.append(Roads.LOCAL)
		layout.phases.append(phase)
		layout.lengths.append(last_length)
		layout.phase_costs[phase - 1] += roundi(first_length * Roads.construction_cost(Roads.LOCAL)) + roundi(last_length * Roads.construction_cost(Roads.LOCAL)) - roundi(old_length * Roads.construction_cost(Roads.LOCAL))
		layout.phase_upkeep[phase - 1] += (first_length + last_length - old_length) * Roads.upkeep(Roads.LOCAL)


static func _near_layout_outline(point: Vector2, outline: PackedVector2Array, reach: float) -> bool:
	for index in range(outline.size()):
		if point.distance_to(Geometry2D.get_closest_point_to_segment(point, outline[index], outline[(index + 1) % outline.size()])) <= reach:
			return true
	return false


# Clip the complete sector lattice to the city once. The old cell-by-cell
# fringe merge depended on iteration order and on a nearby road node, leaving
# broad triangular holes wherever the municipal line crossed the grid.
static func _on_city_outline(point: Vector2, city) -> bool:
	for index in range(city.polygon_km.size()):
		if point.distance_to(Geometry2D.get_closest_point_to_segment(point, city.polygon_km[index], city.polygon_km[(index + 1) % city.polygon_km.size()])) < 0.002:
			return true
	return false


static func _border_neighbors(region, city_id: int, bounds: Rect2) -> Array[int]:
	var result: Array[int] = []
	var city = region.jurisdictions[region.city_jurisdiction_ids[city_id]]
	for other_id in range(region.cities.size()):
		if other_id == city_id:
			continue
		var other = region.jurisdictions[region.city_jurisdiction_ids[other_id]]
		if city.bounds_km.grow(0.03).intersects(other.bounds_km) and bounds.grow(0.03).intersects(other.bounds_km):
			result.append(other_id)
	return result


static func _on_shared_city_border(region, city_id: int, first: Vector2, last: Vector2, neighbors: Array[int]) -> bool:
	var city = region.jurisdictions[region.city_jurisdiction_ids[city_id]]
	var middle: Vector2 = (first + last) * 0.5
	if not _on_city_outline(middle, city):
		return false
	var normal: Vector2 = (last - first).normalized().orthogonal() * 0.02
	var first_side: Vector2 = middle + normal
	var second_side: Vector2 = middle - normal
	var first_inside: bool = city.contains_point(first_side)
	var second_inside: bool = city.contains_point(second_side)
	if first_inside == second_inside:
		return false
	var outside: Vector2 = second_side if first_inside else first_side
	for other_id in neighbors:
		if region.jurisdictions[region.city_jurisdiction_ids[other_id]].contains_point(outside):
			return true
	return false


static func _prune_redundant_edges(region, layout) -> void:
	var neighbors: Array[int] = _border_neighbors(region, layout.city_id, layout.bounds)
	var full_context: Dictionary = DirectionField.city_context(region, layout.city_id, layout.bounds)
	var kept_edges := PackedVector2Array()
	var kept_classes := PackedStringArray()
	var kept_phases := PackedInt32Array()
	var kept_lengths := PackedFloat32Array()
	var kept_paths: Dictionary = {}
	for index in range(layout.edges.size()):
		var edge: Vector2 = layout.edges[index]
		var first: Vector2 = layout.nodes[int(edge.x)]
		var last: Vector2 = layout.nodes[int(edge.y)]
		var redundant_local: bool = layout.classes[index] == Roads.LOCAL and StreetLayoutOps._near_field_arterial(first, last, full_context, 0.075)
		if _on_shared_city_border(region, layout.city_id, first, last, neighbors) or redundant_local:
			if layout.classes[index] != Roads.ARTERIAL:
				layout.phase_costs[layout.phases[index] - 1] -= roundi(layout.lengths[index] * Roads.construction_cost(layout.classes[index]))
				layout.phase_upkeep[layout.phases[index] - 1] -= layout.lengths[index] * Roads.upkeep(layout.classes[index])
			continue
		var new_index: int = kept_edges.size()
		kept_edges.append(edge)
		kept_classes.append(layout.classes[index])
		kept_phases.append(layout.phases[index])
		kept_lengths.append(layout.lengths[index])
		if layout.edge_paths.has(index):
			kept_paths[new_index] = layout.edge_paths[index]
	layout.edges = kept_edges
	layout.classes = kept_classes
	layout.phases = kept_phases
	layout.lengths = kept_lengths
	layout.edge_paths = kept_paths
	layout.canonical_edges.clear()


static func _reserve_border_connector_blocks(layout) -> void:
	var masks: Array[PackedVector2Array] = []
	for seam in layout.border_seams:
		var anchor: int = int(seam["anchor"])
		if anchor < 0:
			continue
		var middle: Vector2 = (seam["from"] + seam["to"]) * 0.5
		masks.append_array(Geometry2D.offset_polyline(PackedVector2Array([layout.nodes[anchor], middle]), 0.014, Geometry2D.JOIN_ROUND, Geometry2D.END_ROUND))
	if masks.is_empty():
		return
	var blocks: Array[Dictionary] = []
	for block in layout.blocks:
		var block_bounds: Rect2 = Geography._bounds(block["polygon"])
		var nearby_masks: Array[PackedVector2Array] = []
		for mask in masks:
			if block_bounds.intersects(Geography._bounds(mask)):
				nearby_masks.append(mask)
		if nearby_masks.is_empty():
			blocks.append(block)
			continue
		var fragments: Array[PackedVector2Array] = [block["polygon"]]
		for mask in nearby_masks:
			var remaining: Array[PackedVector2Array] = []
			for fragment in fragments:
				remaining.append_array(Geometry2D.clip_polygons(fragment, mask))
			fragments = remaining
		for fragment in fragments:
			var area: float = Geography.polygon_area(fragment)
			if area < 0.000015:
				continue
			var part: Dictionary = block.duplicate()
			part["polygon"] = fragment
			part["area_ha"] = area * 100.0
			blocks.append(part)
	layout.blocks = blocks


static func _find_access(region, layout, node_ids: Dictionary, boundary_nodes: Dictionary, reach_km: float = 0.25) -> Dictionary:
	var best_distance: float = reach_km + 0.01
	var best_link_id := -1
	var best_point := Vector2.ZERO
	var best_node := -1
	var exact_nodes: Array[int] = []
	var street_nodes: Dictionary = {}
	for edge in layout.edges:
		street_nodes[int(edge.x)] = true
		street_nodes[int(edge.y)] = true
	for address in boundary_nodes:
		var local_id: int = node_ids[address]
		if not street_nodes.has(local_id):
			continue
		var point: Vector2 = layout.nodes[local_id]
		for link_index in Spatial.near_links(region, point):
			var link = region.road_links[link_index]
			if link.road_class not in [Roads.ARTERIAL, Roads.COLLECTOR] or link.managed_neighborhood_id >= 0 and region.neighborhoods[link.managed_neighborhood_id].development_plan != null and region.neighborhoods[link.managed_neighborhood_id].development_plan.completed_phase == 0:
				continue
			var projected: Vector2 = RoadPlanner.closest_point(link.points, point)
			var distance: float = point.distance_to(projected)
			if distance > reach_km and link.border_city_ids.x < 0:
				continue
			if distance < 0.002:
				exact_nodes.append(local_id)
			if distance < best_distance:
				best_distance = distance
				best_link_id = link.id
				best_point = projected
				best_node = local_id
	if best_link_id < 0:
		return {}
	var result: Dictionary = {"link_id": best_link_id, "node_ids": exact_nodes, "near_id": best_node}
	if best_distance >= 0.002:
		result["connector_point"] = best_point
	elif exact_nodes.is_empty():
		result["node_ids"] = [best_node]
	return result
