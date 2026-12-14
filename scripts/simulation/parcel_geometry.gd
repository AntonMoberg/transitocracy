extends RefCounted

const Geography = preload("res://scripts/simulation/state_geography.gd")
const Character = preload("res://scripts/simulation/neighborhood_character.gd")
const Section = preload("res://scripts/simulation/street_cross_section.gd")


static func buildings(block: Dictionary, zone: String, density: int, character: String = Character.FINE_GRAIN, terrain = null) -> Array:
	var result: Array = []
	for parcel in parcels(block, zone, density, character, terrain):
		result.append_array(parcel["buildings"])
	return result


static func parcels(block: Dictionary, zone: String, density: int, character: String = Character.FINE_GRAIN, terrain = null) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if block["park"]:
		return result
	var outline: PackedVector2Array = block["polygon"]
	if outline.size() < 3:
		return result
	# Lots are cut from the land behind the kerbs: the block's outline runs
	# along its streets' centre lines.
	var polygon: PackedVector2Array = kerb_polygon(block)
	if polygon.size() < 3:
		return result
	var bands: Array[PackedVector2Array] = reserve_bands(block, polygon)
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
	var detached: bool = Character.detached(profile, density, zone)
	# Rows of houses, or of shops with flats over them, want a shallow block,
	# their lots no deeper than a house and its back yard (Philadelphia,
	# Baltimore); a deeper block would leave a wide empty middle. There homes
	# are detached houses, and shops and flats apartment buildings.
	var lot_depth: float = minf(bounds.size.y * (0.5 if bounds.size.y >= 0.045 else 1.0), MAX_LOT_DEPTH_KM)
	var apartments := false
	# A block chosen as row houses keeps its rows, with long back yards.
	if not detached and density <= 1 and profile in [Character.FINE_GRAIN, Character.GARDEN] and zone in ["Residential", "Mixed"] and lot_depth > ROW_LOT_DEPTH_KM and block.get("fabric", "") != "Row houses":
		if zone == "Residential":
			density = 0
			detached = true
			margins = Character.margins_km(profile, density, zone)
		else:
			apartments = true
			margins = Character.margins_km(profile, 2, "Residential")
	# Detached houses: each block has its own lot size, from tight 40 ft lots
	# to airy ones a hundred feet wide, wider on deeper lots, and varying lot
	# to lot.
	var lot_width: float = Character.frontage_km(profile, density, zone)
	if detached:
		lot_width = Character.detached_lot_km(profile, polygon[0]) * (1.0 + 0.4 * _roomy(lot_depth))
	elif apartments:
		lot_width = Character.frontage_km(profile, 2, "Residential")
	# A row-house block's short sides: row houses turned to face them, a small
	# apartment building across the end, or the rows running through to the
	# corner, so no lone house stands at the end of a terrace.
	var row_houses: bool = not detached and not apartments and zone == "Residential" and density <= 1
	var end_styles: Array = []
	if row_houses:
		for side in range(2):
			var roll: float = float(posmod(hash([int(block["seed"]), side, "end"]), 1000)) / 1000.0
			end_styles.append(END_ROWS if roll < END_STYLE_SHARES[0] else (END_FLATS if roll < END_STYLE_SHARES[0] + END_STYLE_SHARES[1] else END_OPEN))
	for lot_spec in lot_rects(bounds, profile, lot_width, int(block["seed"]) if detached else -1, end_styles):
		var rect: Rect2 = lot_spec[0]
		var facing: int = lot_spec[1]
		var end_style: String = "" if facing < 2 or end_styles.is_empty() else String(end_styles[facing - 2])
		var front: Vector2 = _lot_to_block(rect, facing, Vector2((rect.size.x if facing < 2 else rect.size.y) * 0.5, 0.0))
		var front_point: Vector2 = origin + axis * front.x + normal * front.y
		if _front_street_km(block, outline, front_point) < 0.0:
			continue
		# Behind the street's widening reserve, and a step more.
		var reserve: float = _front_reserve_km(block, outline, front_point)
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
		# Setbacks are from the kerb, where the lot starts.
		var footprint: Rect2 = _footprint(zone, profile, density, width, deep, Vector3(maxf(margins.x, reserve + HOUSE_STEP_KM), margins.y, margins.z), rng, detached)
		if end_style == END_FLATS:
			# A small apartment building filling its lot at the end of the
			# block, wall to wall with its neighbours.
			var flats_depth: float = minf(rng.randf_range(.016, .022), deep - footprint.position.y - margins.z)
			footprint = Rect2(Vector2(0.0, footprint.position.y), Vector2(width, maxf(footprint.size.y, flats_depth)))
		elif facing >= 2 and end_style.is_empty() and zone not in ["Commercial", "Mixed"]:
			# A house at the block's end: a wide lot, a house of ordinary
			# width in its middle.
			var span: float = minf(footprint.size.x, lot_width * END_HOUSE_WIDTHS)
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
					# Houses keep off the widening reserve, also along a
					# corner lot's side street.
					var parts: Array = [piece]
					for band in bands:
						var next: Array = []
						for part in parts:
							for cut in Geometry2D.clip_polygons(part, band):
								if Geometry2D.is_polygon_clockwise(cut) != Geometry2D.is_polygon_clockwise(part):
									continue
								next.append(cut)
						parts = next
					for part in parts:
						if part.size() >= 3 and Geography.polygon_area(part) >= 0.000012 and (terrain == null or terrain.footprint_buildable(part)):
							footprints.append(part)
		var apron: Array = []
		for band in bands:
			for piece in Geometry2D.intersect_polygons(lot, band):
				if piece.size() >= 3:
					apron.append(piece)
		var entry: Dictionary = {"polygon": lot, "buildings": footprints, "apron": apron}
		if end_style == END_FLATS:
			entry["level_up"] = 1
		result.append(entry)
	return result


## The block behind its kerbs: each side with a street (block["fronts"]) is
## moved in by the street's half-width. Blocks without marks lose a local
## street's half-width all round.
static func kerb_polygon(block: Dictionary) -> PackedVector2Array:
	var polygon: PackedVector2Array = block["polygon"]
	var fronts: PackedByteArray = block.get("fronts", PackedByteArray())
	var clockwise: bool = Geometry2D.is_polygon_clockwise(polygon)
	var counter: bool = _counter_clockwise(polygon)
	var result: PackedVector2Array = polygon
	for index in range(polygon.size()):
		var half: float = float(fronts[index]) * FRONT_UNIT_KM if fronts.size() == polygon.size() else half_width_m("Local", 1) * 0.001
		if half <= 0.0:
			continue
		var a: Vector2 = polygon[index]
		var b: Vector2 = polygon[(index + 1) % polygon.size()]
		if a.distance_to(b) < 0.0005:
			continue
		var along: Vector2 = (b - a).normalized()
		var inward: Vector2 = _inward(along, counter)
		var strip := PackedVector2Array([a - along * half - inward * half, b + along * half - inward * half, b + along * half + inward * half, a - along * half + inward * half])
		var best := PackedVector2Array()
		var best_area := 0.0
		for piece in Geometry2D.clip_polygons(result, strip):
			if Geometry2D.is_polygon_clockwise(piece) != clockwise:
				continue
			var area: float = absf(Geography.polygon_area(piece))
			if area > best_area:
				best = piece
				best_area = area
		if best.size() < 3:
			return PackedVector2Array()
		result = best
	return result


## Land behind the sidewalks kept for widening (block["reserves"]): strips
## along the block's fronted sides, from the back of the sidewalk inward,
## clipped to the land behind the kerbs. Paved like the sidewalk; houses
## stand behind it.
static func reserve_bands(block: Dictionary, kerb: PackedVector2Array) -> Array[PackedVector2Array]:
	var result: Array[PackedVector2Array] = []
	var polygon: PackedVector2Array = block["polygon"]
	var fronts: PackedByteArray = block.get("fronts", PackedByteArray())
	var reserves: PackedFloat32Array = block.get("reserves", PackedFloat32Array())
	if kerb.size() < 3 or fronts.size() != polygon.size() or reserves.size() != polygon.size():
		return result
	var counter: bool = _counter_clockwise(polygon)
	for index in range(polygon.size()):
		var reserve: float = float(reserves[index]) * 0.001
		if fronts[index] == 0 or reserve <= 0.0:
			continue
		var half: float = float(fronts[index]) * FRONT_UNIT_KM
		var a: Vector2 = polygon[index]
		var b: Vector2 = polygon[(index + 1) % polygon.size()]
		if a.distance_to(b) < 0.0005:
			continue
		var along: Vector2 = (b - a).normalized()
		var inward: Vector2 = _inward(along, counter)
		var reach: float = half + reserve
		var strip := PackedVector2Array([a - along * reach, b + along * reach, b + along * reach + inward * reach, a - along * reach + inward * reach])
		for piece in Geometry2D.intersect_polygons(kerb, strip):
			if piece.size() >= 3 and absf(Geography.polygon_area(piece)) > 0.0000005:
				result.append(piece)
	return result


## Whether the polygon winds counter-clockwise (y up: positive signed area),
## measured near its first vertex: a point-in-polygon test half a metre
## off a side is unreliable at world coordinates in 32-bit floats.
static func _counter_clockwise(polygon: PackedVector2Array) -> bool:
	var twice := 0.0
	for index in range(polygon.size()):
		var p: Vector2 = polygon[index] - polygon[0]
		var q: Vector2 = polygon[(index + 1) % polygon.size()] - polygon[0]
		twice += p.x * q.y - q.x * p.y
	return twice > 0.0


## The inward normal of a side running along `along`: left of it on a
## counter-clockwise polygon, right on a clockwise one.
static func _inward(along: Vector2, counter: bool) -> Vector2:
	return Vector2(-along.y, along.x) if counter else Vector2(along.y, -along.x)


## A house at a block's end is at most this many lot widths wide.
const END_HOUSE_WIDTHS := 1.6
## How a row-house block's short side is built: row houses facing it, one
## small apartment building across it, or nothing (the long rows run to the
## corner). END_STYLE_SHARES are the first two's shares; the rest are open.
const END_ROWS := "rows"
const END_FLATS := "flats"
const END_OPEN := "open"
const END_STYLE_SHARES := [0.4, 0.3]
## How far a house stands behind its street's widening reserve.
const HOUSE_STEP_KM := 0.0015

## How close a street must run to a block side for lots to front it.
const FRONT_KM := 0.015


## Marks, per block, which sides of its polygon have a street:
## block["fronts"][i] is the half-width in decimetres (FRONT_UNIT_KM; centre
## to the lots: half the carriageway, a sidewalk and its verge) of the street
## along the side from vertex i, or 0 for none.
## block["reserves"][i] is the land (m) that street keeps behind its sidewalk
## paved in front of its lots (StreetCrossSection.front): lots run to the verge, houses
## stand behind the reserve. Streets are the layout's open edges and `roads`
## ([polyline, half-width m, reserve m], such as the arterials around the
## district). Lots only front marked sides,
## so a side on water or open land gets none, and houses stand back from the
## kerb, not from the street's centre line.
static func mark_fronts(layout, roads: Array = []) -> void:
	var lines: Array = []
	var halves: Array = []
	var spares: Array = []
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id):
			continue
		var edge: Vector2 = layout.edges[edge_id]
		lines.append(layout.edge_paths.get(edge_id, PackedVector2Array([layout.nodes[int(edge.x)], layout.nodes[int(edge.y)]])))
		halves.append(half_width_m(layout.classes[edge_id], 1))
		spares.append(Section.front(layout.classes[edge_id], 1))
	for road in roads:
		lines.append(road[0])
		halves.append(float(road[1]))
		spares.append(float(road[2]) if road.size() > 2 else Section.front("Local", 1))
	var boxes: Array[Rect2] = []
	for points in lines:
		boxes.append(Geography._bounds(points).grow(FRONT_KM))
	for block_id in range(layout.blocks.size()):
		var block: Dictionary = layout.blocks[block_id]
		var polygon: PackedVector2Array = block["polygon"]
		var fronts := PackedByteArray()
		fronts.resize(polygon.size())
		var reserves := PackedFloat32Array()
		reserves.resize(polygon.size())
		var nearby: Array = []
		var nearby_halves: Array = []
		var nearby_spares: Array = []
		var block_box: Rect2 = Geography._bounds(polygon)
		for index in range(lines.size()):
			if boxes[index].intersects(block_box):
				nearby.append(lines[index])
				nearby_halves.append(halves[index])
				nearby_spares.append(spares[index])
		for index in range(polygon.size()):
			var a: Vector2 = polygon[index]
			var b: Vector2 = polygon[(index + 1) % polygon.size()]
			var hits := 0
			var half := 0.0
			var spare := 0.0
			for share in [0.25, 0.5, 0.75]:
				var line: int = _near_line(a.lerp(b, share), nearby)
				if line >= 0:
					hits += 1
					half = maxf(half, float(nearby_halves[line]))
					spare = maxf(spare, float(nearby_spares[line]))
			fronts[index] = clampi(ceili(half * 0.001 / FRONT_UNIT_KM), 1, 255) if hits >= 2 else 0
			reserves[index] = spare if hits >= 2 else 0.0
		block["fronts"] = fronts
		block["reserves"] = reserves
		layout.blocks[block_id] = block


## Centre line of a street to its lots, in metres: half its carriageway, one
## sidewalk and the grass verge between the sidewalk and the lots.
static func half_width_m(road_class: String, lanes: int) -> float:
	return Section.carriageway(road_class, lanes) * 0.5 + Section.sidewalk(road_class) + Section.verge(road_class)


## block["fronts"] are kept in these units (decimetres), so every street's
## verge comes out its own width rather than rounded to a metre.
const FRONT_UNIT_KM := 0.0001


## The index of a line within FRONT_KM of the point, or -1.
static func _near_line(point: Vector2, lines: Array) -> int:
	for line in range(lines.size()):
		var points: PackedVector2Array = lines[line]
		for index in range(1, points.size()):
			if point.distance_to(Geometry2D.get_closest_point_to_segment(point, points[index - 1], points[index])) < FRONT_KM:
				return line
	return -1


## The street a lot fronts, whose street side has its middle at `point`:
## the half-width (km) of the street along the block side nearest to it, or
## -1 when that side has no street. Blocks without marks (made before
## marking) front a local street on every side.
## The widening reserve (km) of the block side nearest `point`.
static func _front_reserve_km(block: Dictionary, polygon: PackedVector2Array, point: Vector2) -> float:
	var reserves: PackedFloat32Array = block.get("reserves", PackedFloat32Array())
	if reserves.size() != polygon.size():
		return 0.0
	var best := INF
	var side := 0
	for index in range(polygon.size()):
		var distance: float = point.distance_to(Geometry2D.get_closest_point_to_segment(point, polygon[index], polygon[(index + 1) % polygon.size()]))
		if distance < best:
			best = distance
			side = index
	return float(reserves[side]) * 0.001


static func _front_street_km(block: Dictionary, polygon: PackedVector2Array, point: Vector2) -> float:
	var fronts: PackedByteArray = block.get("fronts", PackedByteArray())
	if fronts.size() != polygon.size():
		return half_width_m("Local", 1) * 0.001
	var best := INF
	var side := 0
	for index in range(polygon.size()):
		var distance: float = point.distance_to(Geometry2D.get_closest_point_to_segment(point, polygon[index], polygon[(index + 1) % polygon.size()]))
		if distance < best:
			best = distance
			side = index
	return float(fronts[side]) * FRONT_UNIT_KM if fronts[side] > 0 else -1.0



## The deepest house lot: a deeper block keeps a shared courtyard in its
## middle rather than lots a hundred metres long.
const MAX_LOT_DEPTH_KM := 0.045
## The deepest lot a row house (or a row of shops) stands on.
const ROW_LOT_DEPTH_KM := 0.035
## Lot widths along a row of detached houses, as shares of the block's own.
const LOT_WIDTH_SHARES := [0.8, 1.0, 1.0, 1.2, 1.5]


## How roomy a detached lot `deep` km deep is: 0 for an ordinary 30 m lot to
## 1 for one 45 m deep, with a house and garden to match.
static func _roomy(deep: float) -> float:
	return clampf((deep - 0.030) / 0.015, 0.0, 1.0)

## Lots of a block in its frame (x along its longest side, y across), as
## [Rect2, facing]: facing 0/1 front on the y-low/y-high street, 2/3 on the
## x-low/x-high street. Like grid cities (Manhattan, San Francisco's Sunset,
## Chicago), lots stand back to back in two rows and front the streets along
## the block's long sides, half the block deep. A long block's ends hold two
## or three wider lots facing the street across its short side. A block deeper
## than two lots (Barcelona, Salt Lake City) is lined with lots on all four
## sides around a courtyard left open in its middle.
##
## `end_styles` [x-low end, x-high end] overrides the ends of a two-row block:
## END_ROWS lines one with lots as wide as the rows', END_FLATS with two to
## four wide ones (small apartment buildings, as at San Francisco's corners)
## and END_OPEN leaves it to the rows, which then run to the corner.
static func lot_rects(bounds: Rect2, profile: String, lot_width: float = -1.0, vary_seed: int = -1, end_styles: Array = []) -> Array:
	var result: Array = []
	if lot_width <= 0.0:
		lot_width = Character.frontage_km(profile)
	var height: float = bounds.size.y
	var large: bool = profile == Character.LARGE_PLOT
	var rows: int = 2 if height >= (0.09 if large else 0.045) else 1
	var lot_depth: float = height / float(rows)
	if not large:
		lot_depth = minf(lot_depth, MAX_LOT_DEPTH_KM)
	var courtyard: bool = rows == 2 and height > 2.0 * lot_depth + 0.004
	var end_depth: float = lot_depth if courtyard else minf(lot_depth, 4.0 * lot_width)
	var ends: bool = rows == 2 and not large and bounds.size.x >= 2.0 * end_depth + (2.0 if courtyard else 4.0) * lot_width
	var styled: bool = ends and not courtyard and end_styles.size() == 2
	var lined: Array = [ends, ends]
	if styled:
		lined = [end_styles[0] != END_OPEN, end_styles[1] != END_OPEN]
	var x0: float = bounds.position.x + (end_depth if lined[0] else 0.0)
	var x1: float = bounds.end.x - (end_depth if lined[1] else 0.0)
	var columns: int = clampi(roundi((x1 - x0) / lot_width), 1, 60)
	var rng := RandomNumberGenerator.new()
	rng.seed = vary_seed
	for row in range(rows):
		# Lot lines along the row, as shares of it: even, or (vary_seed set)
		# lots of LOT_WIDTH_SHARES of the width, a different mix each row.
		var cuts: Array = []
		for column in range(columns + 1):
			cuts.append(float(column) / float(columns))
		if vary_seed >= 0:
			var widths: Array = []
			var total := 0.0
			while total < (x1 - x0) - lot_width * 0.5 or widths.is_empty():
				widths.append(lot_width * float(LOT_WIDTH_SHARES[rng.randi() % LOT_WIDTH_SHARES.size()]))
				total += widths[-1]
			cuts = [0.0]
			for width in widths:
				cuts.append(cuts[-1] + width / total)
		for column in range(cuts.size() - 1):
			var a: float = x0 + (x1 - x0) * float(cuts[column])
			var b: float = x0 + (x1 - x0) * float(cuts[column + 1])
			var y: float = bounds.position.y if row == 0 else bounds.end.y - lot_depth
			result.append([Rect2(Vector2(a, y), Vector2(b - a, lot_depth)), row])
	if ends:
		# Around a courtyard the ends are lined with ordinary lots; on a
		# shallow block two or three wide ones span it.
		var count: int = clampi(roundi(height / lot_width), 2, 60) if courtyard else (clampi(roundi(height / (4.0 * lot_width)), 2, 3) if height >= 4.0 * lot_width else 1)
		for side in range(2):
			if not lined[side]:
				continue
			if styled:
				count = clampi(roundi(height / lot_width), 2, 60) if end_styles[side] == END_ROWS else clampi(roundi(height / (4.0 * lot_width)), 2, 4)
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
static func _footprint(zone: String, profile: String, density: int, width: float, deep: float, margins: Vector3, rng: RandomNumberGenerator, detached: bool = false) -> Rect2:
	var front: float = margins.x
	var side: float = margins.y
	var rear: float = margins.z
	var depth: float = rng.randf_range(.015, .020)
	var span: float = width - 2.0 * side
	if detached or Character.detached(profile, density, zone):
		# Bigger houses, set further back, on wider and deeper lots; the
		# house stands in the middle of its lot with side yards.
		var roomy: float = _roomy(deep)
		depth = rng.randf_range(.010, .016) + roomy * rng.randf_range(.002, .006)
		span = clampf(span * rng.randf_range(0.6, 0.85), 0.008, 0.020 + roomy * 0.006)
		front += clampf(width - 0.014, 0.0, 0.016) * rng.randf_range(0.3, 0.6)
		return Rect2(Vector2((width - span) * 0.5 + rng.randf_range(-0.15, 0.15) * (width - span), front), Vector2(span, minf(depth, deep - front - rear)))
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
		if block.has("fabric"):
			var fabric_plan: Dictionary = preload("res://scripts/simulation/urban_fabric.gd").block_plan(block)
			neighborhood.block_zoning[block_id] = ["Residential", "Commercial", "Office", "Mixed", "Industry"].find(fabric_plan.zone) * 3 + int(fabric_plan.density) + 1
			continue
		var chosen: int = posmod(block["seed"], 100)
		var zone_id := 0
		for zone in ["Residential", "Commercial", "Office", "Mixed", "Industry"]:
			chosen -= int(neighborhood.zone_shares[zone])
			if chosen < 0:
				neighborhood.block_zoning[block_id] = zone_id * 3 + int(neighborhood.zone_density[zone]) + 1
				break
			zone_id += 1
