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
## Local streets ending on, or just short of, an arterial join it. Only a
## short gap is bridged (the road's own land and setback): a longer one would
## run a row of parallel stubs across open land between the district and
## the road, which the district's single access collector already crosses.
const LOCAL_ARTERIAL_REACH_KM := 0.04
## A street meeting an arterial at a slant reaches it along its own line
## from up to this far (ARTERIAL_SERVED_KM square off it, at 45°); the
## two sets of a 45° grid's streets meet a straight road alternately, 57 m
## apart for 80 m blocks, so their junctions may stand this close.
const SLANTED_REACH_KM := 0.11
const SLANTED_SPACING_KM := 0.05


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
	# The layout node at each installed point, and for a junction put on the
	# arterial here for a slanted street, its connector edge (else -1).
	var installed_nodes: Array[int] = []
	var installed_connectors: Array[int] = []
	# The street each slanted connector carries on: [its end, direction].
	var installed_lines: Array = []
	var original_count: int = layout.edges.size()
	# A collector left ending near the arterial (a slanted grid's, its side
	# street left out) is linked too; collectors elsewhere already are.
	var degree: Dictionary = {}
	for edge in layout.edges:
		degree[int(edge.x)] = degree.get(int(edge.x), 0) + 1
		degree[int(edge.y)] = degree.get(int(edge.y), 0) + 1
	for edge_id in range(original_count):
		var road_class: String = layout.classes[edge_id]
		if road_class != Roads.LOCAL and road_class != Roads.COLLECTOR:
			continue
		var edge: Vector2 = layout.edges[edge_id]
		for end_id in [int(edge.x), int(edge.y)]:
			if road_class == Roads.COLLECTOR and int(degree.get(end_id, 0)) != 1:
				continue
			var other_id: int = int(edge.y) if end_id == int(edge.x) else int(edge.x)
			var point: Vector2 = layout.nodes[end_id]
			var direction: Vector2 = (point - layout.nodes[other_id]).normalized()
			var best_point := Vector2.ZERO
			var best_distance := LOCAL_ARTERIAL_REACH_KM
			var slanted := false
			# Only a connector carrying the street on straight (within ~10°):
			# one at an angle cuts diagonally across the block beside it. A
			# street meeting the arterial at a slant (a 45° grid beside it)
			# carries on along its own line to where that meets it, as far
			# as the side street it would have met reached (one left out
			# because the arterial serves that side: ARTERIAL_SERVED_KM).
			for link_index in Spatial.near_links(region, point):
				var link = region.road_links[link_index]
				if link.road_class != Roads.ARTERIAL:
					continue
				var projected: Vector2 = RoadPlanner.closest_point(link.points, point)
				var square_on: float = point.distance_to(projected)
				var ahead: Variant = _ray_hit(link.points, point, direction, SLANTED_REACH_KM)
				if ahead != null and square_on >= 0.002 and (projected - point).normalized().dot(direction) < 0.985 and square_on < StreetLayoutOps.ARTERIAL_SERVED_KM:
					var along: float = point.distance_to(ahead)
					if along < SLANTED_REACH_KM and (not slanted or along < best_distance) and (slanted or best_distance >= LOCAL_ARTERIAL_REACH_KM):
						best_point = ahead
						best_distance = along
						slanted = true
					continue
				var distance: float = square_on
				if slanted or distance >= best_distance or distance > 0.002 and (projected - point).normalized().dot(direction) < 0.985:
					continue
				best_point = projected
				best_distance = distance
			if best_distance >= (SLANTED_REACH_KM if slanted else LOCAL_ARTERIAL_REACH_KM):
				continue
			if best_distance >= 0.002 and not _near_layout_outline(point, layout.polygon, 0.03):
				continue
			var connector_middle: Vector2 = (point + best_point) * 0.5
			if best_distance >= 0.002 and Geometry2D.is_point_in_polygon(connector_middle, layout.polygon) and not _near_layout_outline(connector_middle, layout.polygon, 0.03):
				continue
			if best_distance >= 0.002 and StreetLayoutOps._near_field_arterial(point, best_point, road_context, StreetLayoutOps.ARTERIAL_SERVED_KM):
				continue
			# Junctions on the arterial stay apart, but a street reaching one
			# already there (two streets of a slanted grid meeting the
			# arterial at one point) shares it.
			# A slanted street landing just beside one bends a little (under
			# 25°) to meet the arterial there too.
			var spaced := true
			var shared := -1
			for index in range(installed.size()):
				if installed[index].distance_to(best_point) < 0.002:
					shared = installed_nodes[index]
				elif installed[index].distance_to(best_point) < (SLANTED_SPACING_KM if slanted else 0.07):
					spaced = false
					if slanted and shared < 0 and (installed[index] - point).normalized().dot(direction) > cos(deg_to_rad(25.0)):
						shared = installed_nodes[index]
						var connector: int = installed_connectors[index]
						if connector < 0:
							continue
						# Two slanted streets crossing before the arterial run
						# on to where they cross, one street on from there
						# square to the arterial; with no room for that, they
						# meet it halfway between where each would.
						var line: Array = installed_lines[index]
						var crossing: Variant = Geometry2D.line_intersects_line(point, direction, line[0], line[1])
						var foot := Vector2.INF
						if crossing != null and (Vector2(crossing) - point).dot(direction) > 0.0 and (Vector2(crossing) - Vector2(line[0])).dot(line[1]) > 0.0:
							var arterial: PackedVector2Array = _arterial_near(region, crossing)
							if arterial.size() >= 2:
								foot = RoadPlanner.closest_point(arterial, crossing)
						if foot != Vector2.INF and Vector2(crossing).distance_to(foot) > 0.008:
							layout.nodes[shared] = crossing
							layout.arterial_nodes.erase(shared)
							var foot_id: int = layout.nodes.size()
							layout.nodes.append(foot)
							layout.arterial_nodes.append(foot_id)
							StreetLayoutOps._append_edge(layout, shared, foot_id, Roads.COLLECTOR if road_class == Roads.COLLECTOR or layout.classes[connector] == Roads.COLLECTOR else Roads.LOCAL, 1 if road_class == Roads.COLLECTOR or layout.classes[connector] == Roads.COLLECTOR else 2)
							installed[index] = foot
							installed_nodes[index] = foot_id
							installed_connectors[index] = -1
						else:
							var middle: Vector2 = (installed[index] + best_point) * 0.5
							layout.nodes[shared] = middle
							installed[index] = middle
						var connector_edge: Vector2 = layout.edges[connector]
						layout.lengths[connector] = layout.nodes[int(connector_edge.x)].distance_to(layout.nodes[int(connector_edge.y)])
			if shared >= 0:
				if layout.nodes[end_id].distance_to(layout.nodes[shared]) >= 0.002 and not Array(layout.edges).any(func(e: Vector2) -> bool: return int(e.x) == end_id and int(e.y) == shared or int(e.y) == end_id and int(e.x) == shared):
					StreetLayoutOps._append_edge(layout, end_id, shared, road_class, 1 if road_class == Roads.COLLECTOR else 2)
				continue
			if not spaced:
				continue
			installed.append(best_point)
			installed_connectors.append(layout.edges.size() if slanted else -1)
			installed_lines.append([point, direction])
			if best_distance < 0.002:
				installed_nodes.append(end_id)
				if not layout.arterial_nodes.has(end_id):
					layout.arterial_nodes.append(end_id)
			else:
				var anchor_id: int = layout.nodes.size()
				installed_nodes.append(anchor_id)
				layout.nodes.append(best_point)
				layout.arterial_nodes.append(anchor_id)
				StreetLayoutOps._append_edge(layout, end_id, anchor_id, road_class, 1 if road_class == Roads.COLLECTOR else 2)


## The points of the arterial nearest `point`.
static func _arterial_near(region, point: Vector2) -> PackedVector2Array:
	var best := PackedVector2Array()
	var best_distance := INF
	for link_index in Spatial.near_links(region, point):
		var link = region.road_links[link_index]
		if link.road_class != Roads.ARTERIAL:
			continue
		var distance: float = point.distance_to(RoadPlanner.closest_point(link.points, point))
		if distance < best_distance:
			best_distance = distance
			best = link.points
	return best


## Where the ray from `point` along `direction` first meets `path` within
## `reach` km, or null.
static func _ray_hit(path: PackedVector2Array, point: Vector2, direction: Vector2, reach: float) -> Variant:
	var best: Variant = null
	var best_distance := reach
	for index in range(1, path.size()):
		var hit: Variant = Geometry2D.segment_intersects_segment(point, point + direction * reach, path[index - 1], path[index])
		if hit != null and point.distance_to(hit) < best_distance:
			best = hit
			best_distance = point.distance_to(hit)
	return best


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
	var kept_treatments: Dictionary = {}
	for index in range(layout.edges.size()):
		var edge: Vector2 = layout.edges[index]
		var first: Vector2 = layout.nodes[int(edge.x)]
		var last: Vector2 = layout.nodes[int(edge.y)]
		var redundant_local: bool = layout.classes[index] == Roads.LOCAL and StreetLayoutOps._near_field_arterial(first, last, full_context, StreetLayoutOps.ARTERIAL_SERVED_KM)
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
		if layout.treatments.has(index):
			kept_treatments[new_index] = layout.treatments[index]
	layout.treatments = kept_treatments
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
