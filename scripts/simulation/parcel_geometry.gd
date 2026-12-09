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
	var margins: Vector3 = Character.margins_km(profile, density)
	for lot_spec in lot_rects(bounds, profile, zone in ["Commercial", "Mixed"]):
		var rect: Rect2 = lot_spec[0]
		var facing: int = lot_spec[1]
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


## The deepest lot: 125 ft, as in Chicago and San Francisco's Sunset.
const MAX_LOT_DEPTH_KM := 0.038

## Lots of a block in its frame (x along its longest side, y across), as
## [Rect2, facing]: facing 0/1 front on the y-low/y-high street, 2/3 on the
## x-low/x-high street. Like grid cities (Manhattan, San Francisco, Chicago),
## lots stand back to back in two rows and front the local streets along the
## block's long sides. Only shops (`corner_shops`) also take the ends of a
## long block, facing the main street across its short side.
static func lot_rects(bounds: Rect2, profile: String, corner_shops: bool = false) -> Array:
	var result: Array = []
	var lot_width: float = Character.frontage_km(profile)
	var height: float = bounds.size.y
	var rows: int = 2 if height >= (0.09 if profile == Character.LARGE_PLOT else 0.045) else 1
	# Lots are at most MAX_LOT_DEPTH_KM deep; a deeper block keeps its middle
	# as back yards. Industry, large plots and courtyard (perimeter) blocks
	# take the whole depth.
	var lot_depth: float = height / float(rows)
	if profile not in [Character.LARGE_PLOT, Character.COURTYARD]:
		lot_depth = minf(lot_depth, MAX_LOT_DEPTH_KM)
	var end_depth: float = lot_depth
	var ends: bool = corner_shops and rows == 2 and profile != Character.LARGE_PLOT and bounds.size.x >= 2.0 * end_depth + 4.0 * lot_width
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
		var count: int = clampi(roundi(height / lot_width), 1, 16)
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
	if profile == Character.GARDEN and zone == "Residential" and density < 2:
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
