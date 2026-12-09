extends RefCounted

const Geography = preload("res://scripts/simulation/state_geography.gd")
const Character = preload("res://scripts/simulation/neighborhood_character.gd")


static func buildings(block: Dictionary, zone: String, density: int, character: String = Character.FINE_GRAIN, terrain = null) -> Array:
	var result: Array = []
	for parcel in parcels(block, zone, density, character, terrain):
		result.append_array(parcel["buildings"])
	return result


static func parcels(block: Dictionary, zone: String, density: int, character: String = Character.FINE_GRAIN, terrain = null) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if block["park"]:
		return result
	var polygon: PackedVector2Array = block["polygon"]
	if polygon.size() < 3:
		return result
	var axis: Vector2 = polygon[1] - polygon[0]
	for index in range(1, polygon.size()):
		var side: Vector2 = polygon[(index + 1) % polygon.size()] - polygon[index]
		if side.length_squared() > axis.length_squared():
			axis = side
	axis = axis.normalized()
	var normal: Vector2 = axis.orthogonal()
	var origin: Vector2 = polygon[0]
	var initial: Vector2 = Vector2.ZERO
	var bounds := Rect2(initial, Vector2.ZERO)
	for index in range(polygon.size()):
		var offset: Vector2 = polygon[index] - origin
		var local := Vector2(offset.dot(axis), offset.dot(normal))
		bounds = Rect2(local, Vector2.ZERO) if index == 0 else bounds.expand(local)
	var profile: String = Character.LARGE_PLOT if zone == "Industry" else character
	var rng := RandomNumberGenerator.new()
	rng.seed = int(block["seed"])
	var margins: Vector3 = Character.margins_km(profile, density, zone)
	var shops: bool = zone in ["Commercial", "Mixed"]
	for lot_spec in lot_rects(bounds, profile, shops, Character.frontage_km(profile, density, zone)):
		var rect: Rect2 = lot_spec[0]
		var facing: int = lot_spec[1]
		var front: Vector2 = _lot_to_block(rect, facing, Vector2((rect.size.x if facing < 2 else rect.size.y) * 0.5, 0.0))
		if not _fronts_street(block, polygon, origin + axis * front.x + normal * front.y):
			continue
		var strip := PackedVector2Array([
			origin + axis * rect.position.x + normal * rect.position.y,
			origin + axis * rect.end.x + normal * rect.position.y,
			origin + axis * rect.end.x + normal * rect.end.y,
			origin + axis * rect.position.x + normal * rect.end.y,
		])
		var lot := PackedVector2Array()
		var best_area := 0.0
		for piece in Geometry2D.intersect_polygons(polygon, strip):
			var area: float = Geography.polygon_area(piece)
			if area > best_area:
				lot = piece
				best_area = area
		if best_area < 0.00005:
			continue
		# Work in the lot's own frame: u along its street, v away from it.
		var width: float = rect.size.x if facing < 2 else rect.size.y
		var deep: float = rect.size.y if facing < 2 else rect.size.x
		var footprint: Rect2 = _footprint(zone, profile, density, width, deep, margins, rng)
		if facing >= 2 and not shops:
			# A house at the block's end: a wide lot, a house of ordinary
			# width in its middle.
			var span: float = minf(footprint.size.x, Character.frontage_km(profile, density, zone) * END_HOUSE_WIDTHS)
			footprint = Rect2(Vector2(footprint.position.x + (footprint.size.x - span) * 0.5, footprint.position.y), Vector2(span, footprint.size.y))
		var footprints: Array[PackedVector2Array] = []
		if footprint.size.x >= 0.004 and footprint.size.y >= 0.005:
			var envelopes: Array[Rect2] = [footprint]
			if profile == Character.COURTYARD and zone in ["Residential", "Mixed"] and footprint.size.x >= 0.023 and footprint.size.y >= 0.030:
				var wing: float = rng.randf_range(.010, .016)
				var court := Rect2(footprint.position + Vector2(wing, wing), footprint.size - Vector2(wing, wing) * 2.0)
				if court.size.x >= 0.003 and court.size.y >= 0.003:
					envelopes = [
						Rect2(footprint.position, Vector2(footprint.size.x, wing)),
						Rect2(Vector2(footprint.position.x, court.end.y), Vector2(footprint.size.x, footprint.end.y - court.end.y)),
						Rect2(Vector2(footprint.position.x, court.position.y), Vector2(wing, court.size.y)),
						Rect2(Vector2(court.end.x, court.position.y), Vector2(footprint.end.x - court.end.x, court.size.y)),
					]
			for envelope_rect in envelopes:
				var envelope := PackedVector2Array()
				for corner in [envelope_rect.position, Vector2(envelope_rect.end.x, envelope_rect.position.y), envelope_rect.end, Vector2(envelope_rect.position.x, envelope_rect.end.y)]:
					var local: Vector2 = _lot_to_block(rect, facing, corner)
					envelope.append(origin + axis * local.x + normal * local.y)
				for piece in Geometry2D.intersect_polygons(lot, envelope):
					if piece.size() >= 3 and Geography.polygon_area(piece) >= 0.000012 and (terrain == null or terrain.footprint_buildable(piece)):
						footprints.append(piece)
		result.append({"polygon": lot, "buildings": footprints})
	return result


## A house at a block's end is at most this many lot widths wide.
const END_HOUSE_WIDTHS := 1.6

## How close a street must run to a block side for lots to front it.
const FRONT_KM := 0.015


## Marks, per block, which sides of its polygon have a street:
## block["fronts"][i] is 1 when a street runs along the side from vertex i.
## Streets are the layout's open edges and `roads` (polylines, such as the
## arterials around the district). Lots only front marked sides, so a side
## on water or open land gets none.
static func mark_fronts(layout, roads: Array = []) -> void:
	var lines: Array = []
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id):
			continue
		var edge: Vector2 = layout.edges[edge_id]
		lines.append(layout.edge_paths.get(edge_id, PackedVector2Array([layout.nodes[int(edge.x)], layout.nodes[int(edge.y)]])))
	for points in roads:
		lines.append(points)
	var boxes: Array[Rect2] = []
	for points in lines:
		boxes.append(Geography._bounds(points).grow(FRONT_KM))
	for block_id in range(layout.blocks.size()):
		var block: Dictionary = layout.blocks[block_id]
		var polygon: PackedVector2Array = block["polygon"]
		var fronts := PackedByteArray()
		fronts.resize(polygon.size())
		var nearby: Array = []
		var block_box: Rect2 = Geography._bounds(polygon)
		for index in range(lines.size()):
			if boxes[index].intersects(block_box):
				nearby.append(lines[index])
		for index in range(polygon.size()):
			var a: Vector2 = polygon[index]
			var b: Vector2 = polygon[(index + 1) % polygon.size()]
			var hits := 0
			for share in [0.25, 0.5, 0.75]:
				if _near_line(a.lerp(b, share), nearby):
					hits += 1
			fronts[index] = 1 if hits >= 2 else 0
		block["fronts"] = fronts
		layout.blocks[block_id] = block


static func _near_line(point: Vector2, lines: Array) -> bool:
	for points in lines:
		for index in range(1, points.size()):
			if point.distance_to(Geometry2D.get_closest_point_to_segment(point, points[index - 1], points[index])) < FRONT_KM:
				return true
	return false


## Whether a lot whose street side has its middle at `point` fronts a
## street: the block side nearest to it must be one. Blocks without marks
## (made before marking) front streets on every side.
static func _fronts_street(block: Dictionary, polygon: PackedVector2Array, point: Vector2) -> bool:
	var fronts: PackedByteArray = block.get("fronts", PackedByteArray())
	if fronts.size() != polygon.size():
		return true
	var best := INF
	var side := 0
	for index in range(polygon.size()):
		var distance: float = point.distance_to(Geometry2D.get_closest_point_to_segment(point, polygon[index], polygon[(index + 1) % polygon.size()]))
		if distance < best:
			best = distance
			side = index
	return fronts[side] == 1


## The deepest lot: 125 ft, as in Chicago and San Francisco's Sunset.
const MAX_LOT_DEPTH_KM := 0.038

## Lots of a block in its frame (x along its longest side, y across), as
## [Rect2, facing]: facing 0/1 front on the y-low/y-high street, 2/3 on the
## x-low/x-high street. Like grid cities (Manhattan, San Francisco's Sunset,
## Chicago), lots stand back to back in two rows and front the local streets
## along the block's long sides. A long block's ends hold one or two lots
## facing the collector across its short side; shops (`corner_shops`) line
## the whole end.
static func lot_rects(bounds: Rect2, profile: String, corner_shops: bool = false, lot_width: float = -1.0) -> Array:
	var result: Array = []
	if lot_width <= 0.0:
		lot_width = Character.frontage_km(profile)
	var height: float = bounds.size.y
	var rows: int = 2 if height >= (0.09 if profile == Character.LARGE_PLOT else 0.045) else 1
	# Lots are at most MAX_LOT_DEPTH_KM deep; a deeper block keeps its middle
	# as back yards. Industry, large plots and courtyard (perimeter) blocks
	# take the whole depth.
	var lot_depth: float = height / float(rows)
	if profile not in [Character.LARGE_PLOT, Character.COURTYARD]:
		lot_depth = minf(lot_depth, MAX_LOT_DEPTH_KM)
	var end_depth: float = lot_depth
	var ends: bool = rows == 2 and profile != Character.LARGE_PLOT and bounds.size.x >= 2.0 * end_depth + 4.0 * lot_width
	var x0: float = bounds.position.x + (end_depth if ends else 0.0)
	var x1: float = bounds.end.x - (end_depth if ends else 0.0)
	var columns: int = clampi(roundi((x1 - x0) / lot_width), 1, 48)
	for row in range(rows):
		for column in range(columns):
			var a: float = x0 + (x1 - x0) * float(column) / float(columns)
			var b: float = x0 + (x1 - x0) * float(column + 1) / float(columns)
			var y: float = bounds.position.y if row == 0 else bounds.end.y - lot_depth
			result.append([Rect2(Vector2(a, y), Vector2(b - a, lot_depth)), row])
	if ends:
		var count: int = clampi(roundi(height / lot_width), 1, 16) if corner_shops else (2 if height >= 4.0 * lot_width else 1)
		for side in range(2):
			for index in range(count):
				var y: float = bounds.position.y + height * float(index) / float(count)
				var x: float = bounds.position.x if side == 0 else x1
				result.append([Rect2(Vector2(x, y), Vector2(end_depth, height / float(count))), 2 + side])
	return result


## A lot point (u along its street, v away from it) in the block frame.
static func _lot_to_block(rect: Rect2, facing: int, point: Vector2) -> Vector2:
	match facing:
		0: return Vector2(rect.position.x + point.x, rect.position.y + point.y)
		1: return Vector2(rect.position.x + point.x, rect.end.y - point.y)
		2: return Vector2(rect.position.x + point.y, rect.position.y + point.x)
	return Vector2(rect.end.x - point.y, rect.position.y + point.x)


## The building on a lot `width` wide and `deep` deep, in the lot frame.
## Row houses, shops and flats fill the lot's width (party walls, as on
## grid-city streets); detached houses keep side yards.
static func _footprint(zone: String, profile: String, density: int, width: float, deep: float, margins: Vector3, rng: RandomNumberGenerator) -> Rect2:
	var front: float = margins.x
	var side: float = margins.y
	var rear: float = margins.z
	var depth: float = rng.randf_range(.015, .020)
	var span: float = width - 2.0 * side
	if Character.detached(profile, density, zone):
		depth = rng.randf_range(.010, .015)
		span *= rng.randf_range(0.8, 0.95)
	elif profile == Character.COURTYARD and zone in ["Residential", "Mixed"]:
		depth = deep - front - rear
	elif zone == "Industry":
		depth = rng.randf_range(.020, .050)
		span *= rng.randf_range(0.6, 0.9)
	elif zone == "Office":
		depth = rng.randf_range(.015, .025)
	elif zone in ["Commercial", "Mixed"] or density == 2:
		depth = rng.randf_range(.012, .025 if zone == "Commercial" else .020)
	depth = minf(depth, deep - front - rear)
	return Rect2(Vector2(side, front), Vector2(span, depth))


static func update_buildings(neighborhood) -> void:
	if neighborhood.building_model_version>0: return
	if neighborhood.street_layout == null or not neighborhood.development_approved:
		return
	var plan = neighborhood.development_plan
	var demand: float = maxf(plan.design_demand, float(plan.target_housing) * 2.0 + plan.target_jobs)
	neighborhood.built_fraction = maxf(neighborhood.built_fraction, minf(1.0, (float(neighborhood.households) * 2.0 + neighborhood.jobs) / maxf(1.0, demand)))
	var blocks: Array = neighborhood.street_layout.blocks
	neighborhood.block_zoning.resize(blocks.size())
	for block_id in range(blocks.size()):
		var block: Dictionary = blocks[block_id]
		if block["phase"] > plan.completed_phase or block.get("demolished", false) or neighborhood.block_zoning[block_id] != 0 or float(posmod(block["seed"], 1000)) / 1000.0 > neighborhood.built_fraction:
			continue
		var chosen: int = posmod(block["seed"], 100)
		var zone_id := 0
		for zone in ["Residential", "Commercial", "Office", "Mixed", "Industry"]:
			chosen -= int(neighborhood.zone_shares[zone])
			if chosen < 0:
				neighborhood.block_zoning[block_id] = zone_id * 3 + int(neighborhood.zone_density[zone]) + 1
				break
			zone_id += 1
