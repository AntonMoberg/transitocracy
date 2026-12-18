extends RefCounted

const CityPlan = preload("res://scripts/simulation/city_street_plan.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")
const StreetLayoutOps = preload("res://scripts/simulation/street_layout_ops.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const RoadCorridorIndex = preload("res://scripts/simulation/road_corridor_index.gd")
const StreetLines = preload("res://scripts/simulation/street_lines.gd")

const MIN_DIAGONAL_LENGTH_KM = 0.60
const MIN_SPLIT_DEPTH_KM = 0.03
const MIN_BLOCK_AREA_KM2 = 0.000015
const NODE_QUANTIZATION = 100000.0
const MIN_ROAD_FRONTAGE_KM = 0.12
const POLICY_VERSION = 4
## A new street this close to a neighbouring district's street is the same street.
const SHARED_STREET_KM = 0.009
## The largest block, centre line to centre line: real grid cities' blocks
## are at most about 100 m across their short side and 220 m along their long
## one. A design that skips streets keeps them only within this.
const MAX_BLOCK_SHORT_KM = 0.10
const MAX_BLOCK_LONG_KM = 0.22


# A straight arterial can separate two street families. Its city-facing side
# keeps the established grid; the other side owns one chart along the corridor.
static func fill(layout, base: Dictionary, rotated: Dictionary, variant: int, road_context: Dictionary, seed_value: int) -> Dictionary:
	if rotated.get("uniform_far", false):
		var whole_chart: Dictionary = rotated.get("far_chart", rotated)
		var whole_nodes: Dictionary = {}
		var whole_boundary: Dictionary = {}
		var whole_edges: Dictionary = {}
		var whole_families: Array[Dictionary] = []
		whole_families.append(whole_chart.duplicate(true))
		layout.grid_families = whole_families
		_add_lattice(layout, layout.polygon, whole_chart, variant, road_context, seed_value, whole_nodes, whole_boundary, whole_edges)
		layout.grid_axis = whole_chart["axis"]
		layout.grid_origin = whole_chart["origin"]
		layout.grid_column_spacing_km = whole_chart["column_spacing"]
		layout.grid_row_spacing_km = whole_chart["row_spacing"]
		return {"node_ids": whole_nodes, "boundary_nodes": whole_boundary}
	var road_axis: Vector2 = (rotated["road_last"] - rotated["road_first"]).normalized()
	var normal: Vector2 = road_axis.orthogonal() * float(rotated["far_side"])
	var anchor: Vector2 = rotated["road_first"]
	var half_plane := PackedVector2Array([anchor - road_axis * 100.0, anchor + road_axis * 100.0, anchor + road_axis * 100.0 + normal * 100.0, anchor - road_axis * 100.0 + normal * 100.0])
	# Geometry2D's clipping operations use the polygon winding to choose its
	# interior. Reversing the positive side keeps the requested side inside.
	if float(rotated["far_side"]) > 0.0:
		half_plane.reverse()
	var rotated_parts: Array[PackedVector2Array] = Geometry2D.intersect_polygons(layout.polygon, half_plane)
	var base_parts: Array[PackedVector2Array] = Geometry2D.clip_polygons(layout.polygon, half_plane)
	# Geometry2D may return the opposite half depending on the winding of the
	# source polygon. Identify sides from the actual clipped geometry.
	var probe_parts: Array[PackedVector2Array] = rotated_parts if not rotated_parts.is_empty() else base_parts
	if not probe_parts.is_empty():
		var probe := Vector2.ZERO
		for point in probe_parts[0]:
			probe += point
		probe /= float(probe_parts[0].size())
		var probe_far: bool = road_axis.cross(probe - anchor) * float(rotated["far_side"]) > 0.0
		if probe_far == rotated_parts.is_empty():
			var swapped: Array[PackedVector2Array] = rotated_parts
			rotated_parts = base_parts
			base_parts = swapped
	var base_chart: Dictionary = rotated.get("base_chart", base)
	var far_chart: Dictionary = rotated.get("far_chart", rotated)
	if far_chart != rotated:
		far_chart = far_chart.duplicate(true)
		far_chart["road_first"] = rotated["road_first"]
		far_chart["road_last"] = rotated["road_last"]
		far_chart["far_side"] = rotated["far_side"]
	var node_ids: Dictionary = {}
	var boundary_nodes: Dictionary = {}
	var edge_ids: Dictionary = {}
	var families: Array[Dictionary] = []
	families.append(base_chart.duplicate(true))
	families.append(far_chart.duplicate(true))
	layout.grid_families = families
	for part in base_parts:
		_add_lattice(layout, part, base_chart, variant, road_context, seed_value, node_ids, boundary_nodes, edge_ids)
	for part in rotated_parts:
		_add_lattice(layout, part, far_chart, variant, road_context, seed_value, node_ids, boundary_nodes, edge_ids)
	var rotated_area := 0.0
	var base_area := 0.0
	for part in rotated_parts:
		rotated_area += Geography.polygon_area(part)
	for part in base_parts:
		base_area += Geography.polygon_area(part)
	if rotated_area > base_area:
		layout.grid_axis = far_chart["axis"]
		layout.grid_origin = far_chart["origin"]
		layout.grid_column_spacing_km = far_chart["column_spacing"]
		layout.grid_row_spacing_km = far_chart["row_spacing"]
	else:
		layout.grid_axis = base_chart["axis"]
		layout.grid_origin = base_chart["origin"]
		layout.grid_column_spacing_km = base_chart["column_spacing"]
		layout.grid_row_spacing_km = base_chart["row_spacing"]
	return {"node_ids": node_ids, "boundary_nodes": boundary_nodes}


## A fused district: each piece {polygon, chart} gets its own street grid,
## all in one layout. Where pieces meet, their streets along the seam become
## one street, split at every junction from either side, so the grids join.
static func fill_pieces(layout, pieces: Array, variant: int, road_context: Dictionary, seed_value: int) -> Dictionary:
	var node_ids: Dictionary = {}
	var boundary_nodes: Dictionary = {}
	var edge_ids: Dictionary = {}
	var families: Array[Dictionary] = []
	var largest: Dictionary = {}
	var largest_area := -1.0
	for piece in pieces:
		families.append(piece.chart.duplicate(true))
		_add_lattice(layout, piece.polygon, piece.chart, variant, road_context, seed_value, node_ids, boundary_nodes, edge_ids)
		var area: float = absf(Geography.polygon_area(piece.polygon))
		if area > largest_area:
			largest_area = area
			largest = piece.chart
	layout.grid_families = families
	layout.grid_axis = largest["axis"]
	layout.grid_origin = largest["origin"]
	layout.grid_column_spacing_km = largest["column_spacing"]
	layout.grid_row_spacing_km = largest["row_spacing"]
	_merge_seams(layout, node_ids)
	return {"node_ids": node_ids, "boundary_nodes": boundary_nodes}


## Joins the street grids of a fused district's pieces: junctions a few
## metres apart become one, a street with another grid's junction on it is
## split there, and streets the pieces both laid along their seam are kept
## once.
static func _merge_seams(layout, node_ids: Dictionary) -> void:
	const SAME_KM := 0.004
	const ON_KM := 0.0008
	var merged: PackedInt32Array = PackedInt32Array()
	merged.resize(layout.nodes.size())
	for id in range(layout.nodes.size()):
		merged[id] = id
		for other in range(id):
			if merged[other] == other and layout.nodes[id].distance_to(layout.nodes[other]) < SAME_KM:
				merged[id] = other
				break
	for key in node_ids:
		node_ids[key] = merged[int(node_ids[key])]
	for block in layout.blocks:
		var nodes := PackedInt32Array()
		for id in block.nodes:
			nodes.append(merged[id])
		block["nodes"] = nodes
	var old_edges: Array = []
	for edge_id in range(layout.edges.size()):
		old_edges.append([merged[int(layout.edges[edge_id].x)], merged[int(layout.edges[edge_id].y)], layout.classes[edge_id], layout.phases[edge_id]])
	layout.edges = PackedVector2Array()
	layout.classes = PackedStringArray()
	layout.phases = PackedInt32Array()
	layout.lengths = PackedFloat32Array()
	layout.canonical_edges = {}
	for index in range(layout.phase_costs.size()):
		layout.phase_costs[index] = 0
		layout.phase_upkeep[index] = 0.0
	var live: Array[int] = []
	for id in range(layout.nodes.size()):
		if merged[id] == id:
			live.append(id)
	var seen: Dictionary = {}
	for edge in old_edges:
		var first: int = edge[0]
		var last: int = edge[1]
		if first == last:
			continue
		var a: Vector2 = layout.nodes[first]
		var b: Vector2 = layout.nodes[last]
		var on: Array = []
		for id in live:
			if id == first or id == last:
				continue
			var point: Vector2 = layout.nodes[id]
			var t: float = (point - a).dot(b - a) / maxf(0.000001, a.distance_squared_to(b))
			if t > 0.0 and t < 1.0 and point.distance_to(a.lerp(b, t)) < ON_KM:
				on.append([t, id])
		on.sort_custom(func(x: Array, y: Array) -> bool: return float(x[0]) < float(y[0]))
		var chain: Array = [first]
		for item in on:
			chain.append(item[1])
		chain.append(last)
		for index in range(1, chain.size()):
			var from_id: int = chain[index - 1]
			var to_id: int = chain[index]
			var pair: String = "%d|%d" % [mini(from_id, to_id), maxi(from_id, to_id)]
			if seen.has(pair):
				# A seam street both pieces laid: keep the busier class of the two.
				if StreetLines.CLASSES.find(edge[2]) > StreetLines.CLASSES.find(layout.classes[int(seen[pair])]):
					layout.classes[int(seen[pair])] = edge[2]
				continue
			seen[pair] = layout.edges.size()
			StreetLayoutOps._append_edge(layout, from_id, to_id, edge[2], edge[3])
			var from_key: String = layout.canonical_nodes.get(from_id, str(from_id))
			var to_key: String = layout.canonical_nodes.get(to_id, str(to_id))
			layout.canonical_edges[layout.edges.size() - 1] = "%s|%s" % [from_key, to_key] if from_key < to_key else "%s|%s" % [to_key, from_key]


## The variant a chart can take: a skipped row or column only where the
## doubled block stays within MAX_BLOCK_SHORT_KM by MAX_BLOCK_LONG_KM.
static func block_variant(chart: Dictionary, variant: int) -> int:
	var along: float = float(chart["column_spacing"])
	var across: float = float(chart["row_spacing"])
	var fits := func(a: float, b: float) -> bool: return minf(a, b) <= MAX_BLOCK_SHORT_KM + 0.0005 and maxf(a, b) <= MAX_BLOCK_LONG_KM + 0.0005
	var skip_columns: bool = variant in [2, 3] and fits.call(along * 2.0, across)
	var skip_rows: bool = variant in [1, 3] and fits.call(along * (2.0 if skip_columns else 1.0), across * 2.0)
	if skip_rows and skip_columns:
		return 3
	if skip_rows:
		return 1
	return 2 if skip_columns else 0


static func _add_lattice(layout, part: PackedVector2Array, chart: Dictionary, variant: int, road_context: Dictionary, seed_value: int, node_ids: Dictionary, boundary_nodes: Dictionary, edge_ids: Dictionary) -> void:
	if part.size() < 3 or Geography.polygon_area(part) < MIN_BLOCK_AREA_KM2:
		return
	variant = block_variant(chart, variant)
	var axis: Vector2 = chart["axis"]
	var normal: Vector2 = axis.orthogonal()
	var origin: Vector2 = chart["origin"]
	var x_spacing: float = chart["column_spacing"]
	var y_spacing: float = chart["row_spacing"]
	var chart_key: String = str(chart.get("key", chart.get("plan_key", "city")))
	var low := Vector2(INF, INF)
	var high := Vector2(-INF, -INF)
	for point in part:
		var local := Vector2((point - origin).dot(axis) / x_spacing, (point - origin).dot(normal) / y_spacing)
		low = low.min(local)
		high = high.max(local)
	var columns: Array[int] = []
	var rows: Array[int] = []
	var column_coordinates: PackedFloat32Array = chart.get("column_coordinates", PackedFloat32Array())
	if column_coordinates.is_empty():
		for x in range(floori(low.x) - 1, ceili(high.x) + 2):
			if variant not in [2, 3] or posmod(x, 2) == 0:
				columns.append(x)
	else:
		# Portal columns are irregular near the arterial. Beyond their projected
		# range, continue the same chart at its average spacing.
		var first_index: int = _nearest_column_index(column_coordinates, low.x) - 3
		var last_index: int = _nearest_column_index(column_coordinates, high.x) + 3
		for x in range(first_index, last_index + 1):
			var coordinate: float = _column_coordinate(column_coordinates, x)
			if coordinate < low.x - 2.0 or coordinate > high.x + 2.0:
				continue
			if variant not in [2, 3] or posmod(x, 2) == 0:
				columns.append(x)
	for y in range(floori(low.y) - 1, ceili(high.y) + 2):
		if variant not in [1, 3] or posmod(y, 2) == 0:
			rows.append(y)
	for row in range(rows.size() - 1):
		for column in range(columns.size() - 1):
			var x0: int = columns[column]
			var x1: int = columns[column + 1]
			var y0: int = rows[row]
			var y1: int = rows[row + 1]
			var x0_coordinate: float = float(x0) if column_coordinates.is_empty() else _column_coordinate(column_coordinates, x0)
			var x1_coordinate: float = float(x1) if column_coordinates.is_empty() else _column_coordinate(column_coordinates, x1)
			var quad := PackedVector2Array([
				origin + axis * (x0_coordinate * x_spacing) + normal * (float(y0) * y_spacing),
				origin + axis * (x1_coordinate * x_spacing) + normal * (float(y0) * y_spacing),
				origin + axis * (x1_coordinate * x_spacing) + normal * (float(y1) * y_spacing),
				origin + axis * (x0_coordinate * x_spacing) + normal * (float(y1) * y_spacing),
			])
			var piece_index := 0
			for clipped in Geometry2D.intersect_polygons(quad, part):
				piece_index += 1
				if clipped.size() < 3 or Geography.polygon_area(clipped) < MIN_BLOCK_AREA_KM2 or StreetLayoutOps.triangulate(clipped).is_empty():
					continue
				var vertices := PackedInt32Array()
				for point in clipped:
					var key: String = _chart_node_key(layout.city_id, point, chart)
					if not node_ids.has(key):
						var local_id: int = layout.nodes.size()
						node_ids[key] = local_id
						layout.nodes.append(point)
						layout.canonical_nodes[local_id] = key
					vertices.append(node_ids[key])
					if _point_on_outline(point, layout.polygon) or _point_on_arterial(point, road_context):
						boundary_nodes[key] = true
				for index in range(vertices.size()):
					var first_id: int = vertices[index]
					var last_id: int = vertices[(index + 1) % vertices.size()]
					var first: Vector2 = layout.nodes[first_id]
					var last: Vector2 = layout.nodes[last_id]
					if first_id == last_id or first.distance_to(last) < 0.015:
						continue
					var first_key: String = layout.canonical_nodes[first_id]
					var last_key: String = layout.canonical_nodes[last_id]
					var edge_key: String = "%s|%s" % [first_key, last_key] if first_key < last_key else "%s|%s" % [last_key, first_key]
					if edge_ids.has(edge_key):
						continue
					edge_ids[edge_key] = true
					if _road_already_covers(first, last, road_context) or _on_chart_divider(first, last, chart):
						continue
					var road_class: String = Roads.COLLECTOR if _collector_line(first, last, chart, variant) else Roads.LOCAL
					# A class painted on the line in zoning wins (StreetLines).
					road_class = StreetLines.class_for(chart.get("street_classes", {}), first, last, road_class)
					StreetLayoutOps._append_edge(layout, first_id, last_id, road_class, 2 if road_class == Roads.LOCAL else 1)
					layout.canonical_edges[layout.edges.size() - 1] = edge_key
				StreetLayoutOps._append_block_polygon(layout, clipped, vertices, 2, hash("%d:%s:%d:%d:%d" % [seed_value, chart_key, x0, y0, variant]), false, false)
				var block: Dictionary = layout.blocks[-1]
				block["canonical_id"] = "%s:%d:%d:%d:%d" % [chart_key, x0, y0, variant, piece_index]
				layout.blocks[-1] = block


static func _column_coordinate(coordinates: PackedFloat32Array, index: int) -> float:
	if index < 0:
		return coordinates[0] + float(index)
	if index >= coordinates.size():
		return coordinates[-1] + float(index - coordinates.size() + 1)
	return coordinates[index]


static func _nearest_column_index(coordinates: PackedFloat32Array, value: float) -> int:
	if value < coordinates[0]:
		return roundi(value - coordinates[0])
	if value > coordinates[-1]:
		return coordinates.size() - 1 + roundi(value - coordinates[-1])
	var low := 0
	var high: int = coordinates.size() - 1
	while low < high:
		var middle: int = (low + high) / 2
		if coordinates[middle] < value:
			low = middle + 1
		else:
			high = middle
	if low > 0 and absf(coordinates[low - 1] - value) < absf(coordinates[low] - value):
		return low - 1
	return low


static func _point_key(city_id: int, point: Vector2) -> String:
	return "%d:p:%d:%d" % [city_id, roundi(point.x * NODE_QUANTIZATION), roundi(point.y * NODE_QUANTIZATION)]


static func _chart_node_key(city_id: int, point: Vector2, chart: Dictionary) -> String:
	if chart.has("plan_key"):
		var address: Vector2i = CityPlan.address(point, chart)
		if point.distance_to(CityPlan.base_junction(chart, address)) < 0.00001:
			return "%d:%d:%d" % [city_id, address.x, address.y]
	return _point_key(city_id, point)


static func _point_on_outline(point: Vector2, outline: PackedVector2Array) -> bool:
	for index in range(outline.size()):
		if point.distance_to(Geometry2D.get_closest_point_to_segment(point, outline[index], outline[(index + 1) % outline.size()])) < 0.001:
			return true
	return false


static func _point_on_arterial(point: Vector2, road_context: Dictionary) -> bool:
	for road in road_context.get("roads", []):
		if point.distance_to(Geometry2D.get_closest_point_to_segment(point, road["first"], road["last"])) < 0.02:
			return true
	return false


static func _road_already_covers(first: Vector2, last: Vector2, road_context: Dictionary) -> bool:
	return StreetLayoutOps._near_field_arterial(first, last, road_context, StreetLayoutOps.ARTERIAL_SERVED_KM) or _on_district_street(first, last, road_context)


## Neighbouring districts already have streets along this edge (within
## SHARED_STREET_KM, parallel), together over its whole length: their streets
## may be split at other junctions than this edge's.
static func _on_district_street(first: Vector2, last: Vector2, road_context: Dictionary) -> bool:
	var direction: Vector2 = (last - first).normalized()
	var parallel: Array = []
	for street in road_context.get("district_streets", []):
		var a: Vector2 = street[0]
		var b: Vector2 = street[1]
		if a.distance_to(b) > 0.0005 and absf(direction.dot((b - a).normalized())) >= 0.98:
			parallel.append(street)
	if parallel.is_empty():
		return false
	var samples: int = maxi(3, ceili(first.distance_to(last) / 0.02))
	for index in range(samples):
		var point: Vector2 = first.lerp(last, (float(index) + 0.5) / float(samples))
		if not parallel.any(func(street) -> bool: return point.distance_to(Geometry2D.get_closest_point_to_segment(point, street[0], street[1])) < SHARED_STREET_KM):
			return false
	return true


static func _on_chart_divider(first: Vector2, last: Vector2, chart: Dictionary) -> bool:
	if not chart.has("road_first"):
		return false
	var axis: Vector2 = (chart["road_last"] - chart["road_first"]).normalized()
	var anchor: Vector2 = chart["road_first"]
	return absf(axis.cross(first - anchor)) < 0.002 and absf(axis.cross(last - anchor)) < 0.002


## Like Manhattan's avenues, the streets across the blocks' short sides are
## collectors and the streets along their long sides are local: houses front
## the quiet street and traffic crosses the grid on the main one.
static func _collector_line(first: Vector2, last: Vector2, chart: Dictionary, variant: int = 0) -> bool:
	var axis: Vector2 = chart["axis"]
	var normal: Vector2 = axis.orthogonal()
	var delta: Vector2 = (last - first).normalized()
	# Block extent along the axis and across it, with skipped lines.
	var along: float = float(chart["column_spacing"]) * (2.0 if variant in [2, 3] else 1.0)
	var across: float = float(chart["row_spacing"]) * (2.0 if variant in [1, 3] else 1.0)
	if along >= across:
		return absf(delta.dot(normal)) > 0.998
	return absf(delta.dot(axis)) > 0.998
