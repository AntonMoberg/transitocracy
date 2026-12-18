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
	# Offices on a small block stand on ordinary lots, back to back, a strip
	# of parking in front; on a big block, in the middle of a large lot.
	var big_block: bool = bounds.size.x * bounds.size.y >= BIG_LOT_BLOCK_KM2
	if profile == Character.LARGE_PLOT and zone == "Office" and not big_block:
		profile = Character.GARDEN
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
	# Some row houses have garages in their fronts (San Francisco's
	# Sunset): set back for a car before the door. (Not those of a town
	# centre's perimeter blocks: wall to wall at the sidewalk.)
	var garaged: bool = row_houses
	var row_index: Dictionary = {} # facing -> lots so far along it
	var end_styles: Array = []
	if row_houses:
		for side in range(2):
			var roll: float = float(posmod(hash([int(block["seed"]), side, "end"]), 1000)) / 1000.0
			end_styles.append(END_ROWS if roll < END_STYLE_SHARES[0] else (END_FLATS if roll < END_STYLE_SHARES[0] + END_STYLE_SHARES[1] else END_OPEN))
	# Town centres are perimeter blocks: buildings wall to wall along every
	# street, the short ends too. A downtown block is built nearly solid; a
	# core block keeps a courtyard (often parking) in its middle.
	var fabric: String = String(block.get("lots_fabric", block.get("fabric", "")))
	var perimeter: bool = profile == Character.COURTYARD and not detached
	var solid: bool = perimeter and fabric == DOWNTOWN_FABRIC
	var parking: String = _parking_style(block, zone, density, profile, perimeter, solid)
	# Offices and shops in the centre on narrower lots than its flats: more
	# buildings to a block, each its own height.
	if perimeter and zone != "Residential":
		lot_width = PERIMETER_LOT_KM
	# A big-box store takes the whole block.
	var big_box: bool = fabric == BIG_BOX_FABRIC
	if big_box:
		lot_width = bounds.size.x
	var lot_seed: int = int(block["seed"]) if detached or perimeter else -1
	# The long rows' front lines, for end rows to keep within.
	var row_insets := Vector2.ZERO
	if garaged and not perimeter:
		var middle: float = bounds.get_center().x
		row_insets = Vector2(
			maxf(margins.x, _front_reserve_km(block, outline, origin + axis * middle + normal * bounds.position.y) + ROW_GARAGE_STEP_KM),
			maxf(margins.x, _front_reserve_km(block, outline, origin + axis * middle + normal * bounds.end.y) + ROW_GARAGE_STEP_KM))
	for lot_spec in lot_rects(bounds, profile, lot_width, lot_seed, end_styles, (SOLID_END_KM if solid else PERIMETER_END_KM) if perimeter else -1.0, PERIMETER_WIDTH_SHARES if perimeter else LOT_WIDTH_SHARES, row_insets):
		var rect: Rect2 = lot_spec[0]
		var facing: int = lot_spec[1]
		# A lot as deep as the block fronts the wider of its two streets
		# (a store's parking faces the arterial).
		if profile == Character.LARGE_PLOT and facing == 0 and rect.size.y >= bounds.size.y - 0.001:
			var middle_x: float = rect.get_center().x
			var low_street: float = _front_street_km(block, outline, origin + axis * middle_x + normal * bounds.position.y)
			var high_street: float = _front_street_km(block, outline, origin + axis * middle_x + normal * bounds.end.y)
			if high_street > low_street + 0.0005:
				facing = 1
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
		var front_km: float = maxf(margins.x, reserve + HOUSE_STEP_KM)
		var drive_side := Vector2.ZERO # toward the end of the house with its garage
		if garaged and not perimeter and end_style in ["", END_ROWS]:
			# House by house; the garages at alternate ends, so two
			# neighbours' drives come side by side.
			var index: int = row_index.get(facing, 0)
			row_index[facing] = index + 1
			# All on one line, a car's length behind the reserve; now and
			# then one without a garage stands a little forward or back.
			var garage: bool = float(posmod(hash([int(block["seed"]), facing, index, "garage"]), 1000)) / 1000.0 < ROW_GARAGE_HOUSES
			var odd: float = float(posmod(hash([int(block["seed"]), facing, index, "step"]), 1000)) / 1000.0
			var shift: float = 0.0
			if not garage and odd < ROW_ODD_SHARE:
				var way: float = -1.0 if odd < ROW_ODD_SHARE * 0.5 else 1.0
				shift = way * lerpf(ROW_ODD_KM.x, ROW_ODD_KM.y, fmod(odd * 7.0, 1.0))
			var set_back: float = maxf(front_km, reserve + ROW_GARAGE_STEP_KM + shift)
			# The step back comes out of the back yard; a lot too shallow
			# for a whole house so stays at the front, with no garage.
			# (Across a block's end the houses fill their lots to the back,
			# against the long rows' end walls, and always keep the line.)
			if end_style == END_ROWS or deep - set_back - ROW_GARAGE_REAR_KM >= ROW_HOUSE_MIN_DEPTH_KM:
				front_km = set_back
				if garage:
					var along: Vector2 = axis if facing < 2 else normal
					drive_side = along if index % 2 == 0 else -along
		var rear_km: float = clampf(deep - front_km - ROW_HOUSE_MAX_DEPTH_KM, ROW_GARAGE_REAR_KM, margins.z) if garaged and not perimeter else margins.z
		var footprint: Rect2 = _footprint(zone, profile, density, width, deep, Vector3(front_km, margins.y, rear_km), rng, detached)
		var parking_rects: Array[Rect2] = []
		if perimeter:
			# Full width; to the back of the lot on a solid block and on the
			# block's ends (they meet the rows' end walls), else a wing
			# around the courtyard.
			var wing: float = deep - front_km if solid or facing >= 2 else minf(rng.randf_range(.014, .022), deep - front_km - .004)
			footprint = Rect2(Vector2(0.0, front_km), Vector2(width, wing))
		elif end_style in [END_FLATS, END_ROWS]:
			# Across the block's end, buildings fill their lots, wall to
			# wall with the long rows' end houses: no back yards there.
			var house_deep: float = deep - footprint.position.y
			footprint = Rect2(Vector2(0.0, footprint.position.y), Vector2(width, house_deep))
			if end_style == END_ROWS and garaged and not perimeter:
				# The corner houses keep to the long rows' front line.
				var low: float = footprint.position.x
				var high: float = footprint.end.x
				if rect.position.y <= bounds.position.y + 0.0001:
					low = maxf(low, row_insets.x)
				if rect.end.y >= bounds.end.y - 0.0001:
					high = minf(high, width - row_insets.y)
				footprint = Rect2(Vector2(low, footprint.position.y), Vector2(maxf(0.0, high - low), footprint.size.y))
		elif parking == PARKING_FRONT and profile == Character.LARGE_PLOT and (big_box or big_block):
			# A big store toward the back of its block, parking across its
			# front and down its sides; an office park's building in the
			# middle of a large lot, parking all round it.
			front_km = maxf(.0015, reserve + HOUSE_STEP_KM)
			var room: float = deep - front_km - FRONT_PARKING_REAR_KM
			var depth: float = minf(rng.randf_range(.026, .036) if big_box else rng.randf_range(.018, .026), room * (0.55 if big_box else 0.45))
			var span: float = width * (rng.randf_range(0.55, 0.75) if big_box else rng.randf_range(0.35, 0.55))
			var x: float = (width - span) * (rng.randf_range(0.3, 0.7) if big_box else rng.randf_range(0.45, 0.55))
			var y: float = deep - FRONT_PARKING_REAR_KM - depth if big_box else front_km + (room - depth) * rng.randf_range(0.45, 0.6)
			footprint = Rect2(Vector2(x, y), Vector2(span, depth))
			parking_rects.append(Rect2(Vector2(.001, front_km), Vector2(width - .002, y - .002 - front_km)))
			if not big_box and deep - footprint.end.y - .002 >= .008:
				parking_rects.append(Rect2(Vector2(.001, footprint.end.y + .002), Vector2(width - .002, deep - footprint.end.y - .003)))
			for side_rect in [Rect2(Vector2(.001, y - .002), Vector2(x - .003, depth + .004)), Rect2(Vector2(footprint.end.x + .002, y - .002), Vector2(width - footprint.end.x - .003, depth + .004))]:
				if side_rect.size.x >= .008:
					parking_rects.append(side_rect)
		elif parking == PARKING_FRONT:
			# Offices and stores out of the centre: parking between the
			# street and the building, as much as the lot leaves.
			# The parking is the setback: it starts behind the sidewalk.
			front_km = maxf(.0015, reserve + HOUSE_STEP_KM)
			var building_depth: float = minf(rng.randf_range(.012, .018), deep - front_km - FRONT_PARKING_REAR_KM)
			var lot_depth_front: float = minf(rng.randf_range(.016, .024), deep - front_km - building_depth - FRONT_PARKING_REAR_KM)
			if lot_depth_front < .008:
				lot_depth_front = 0.0
			var span: float = width - 2.0 * maxf(margins.y, .003)
			footprint = Rect2(Vector2((width - span) * 0.5, front_km + lot_depth_front), Vector2(span, building_depth))
			if lot_depth_front > 0.0:
				parking_rects.append(Rect2(Vector2(.001, front_km), Vector2(width - .002, lot_depth_front - .0015)))
		elif facing >= 2 and end_style.is_empty() and zone not in ["Commercial", "Mixed"]:
			# A house at the block's end: a wide lot, a house of ordinary
			# width in its middle.
			var span: float = minf(footprint.size.x, lot_width * END_HOUSE_WIDTHS)
			footprint = Rect2(Vector2(footprint.position.x + (footprint.size.x - span) * 0.5, footprint.position.y), Vector2(span, footprint.size.y))
		var footprints: Array[PackedVector2Array] = []
		if footprint.size.x >= 0.004 and footprint.size.y >= 0.005:
			var envelopes: Array[Rect2] = [footprint]
			if profile == Character.COURTYARD and not perimeter and zone in ["Residential", "Mixed"] and footprint.size.x >= 0.023 and footprint.size.y >= 0.030:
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
		# Parking behind the building: shops' and flats' back lots, a core
		# block's courtyard.
		if parking == PARKING_REAR and facing < 2 and not footprints.is_empty():
			var behind: float = footprint.end.y + .0015
			if deep - behind >= .006:
				parking_rects.append(Rect2(Vector2(0.0, behind), Vector2(width, deep - behind)))
		var paved: Array = []
		for parking_rect in parking_rects:
			for piece in Geometry2D.intersect_polygons(lot, _lot_polygon(rect, facing, parking_rect, origin, axis, normal)):
				if piece.size() >= 3 and Geography.polygon_area(piece) >= .00005:
					paved.append(piece)
		var entry: Dictionary = {"polygon": lot, "buildings": footprints, "apron": apron, "back": [normal, -normal, axis, -axis][facing]}
		if not paved.is_empty():
			entry["parking"] = paved
			# Stalls run along the street the lot fronts.
			entry["parking_axis"] = axis if facing < 2 else normal
		if big_box:
			entry["big_box"] = true
		if drive_side != Vector2.ZERO and not footprints.is_empty():
			entry["drive_side"] = drive_side
		if end_style == END_FLATS:
			entry["level_up"] = 1
		# Now and then a dense lot is a parking garage.
		elif not footprints.is_empty() and facing < 2 and width >= GARAGE_MIN_WIDTH_KM and (solid or perimeter and zone != "Residential") and posmod(hash([int(block["seed"]), lot_spec[0].position, "garage"]), 1000) < (GARAGE_SHARE_SOLID if solid else GARAGE_SHARE_PERIMETER) * 1000.0:
			entry["garage"] = true
			entry.erase("parking")
			entry.erase("parking_axis")
		result.append(entry)
	return result


## The fabric of whole-block stores (UrbanFabric.BIG_BOX).
const BIG_BOX_FABRIC := "Big box"
## The fabric whose blocks are built solid (UrbanFabric.DOWNTOWN).
const DOWNTOWN_FABRIC := "Downtown"
## Depth of the buildings across a perimeter block's ends: a core block's
## (its courtyard between them) and a solid downtown block's.
const PERIMETER_END_KM := 0.020
const SOLID_END_KM := 0.026
## A block at least this big (km², behind its kerbs) gives an office park
## large lots, its buildings in the middle; a smaller one garden lots.
const BIG_LOT_BLOCK_KM2 := 0.0075
## The yard behind an office park's building.
const FRONT_PARKING_REAR_KM := 0.003
## Lot width of offices and shops in a perimeter block.
const PERIMETER_LOT_KM := 0.026
## The shortest stretch of a perimeter block's long sides left between the
## buildings across its ends.
const PERIMETER_MIDDLE_KM := 0.015
## A parking garage is long along its street: only on lots this wide.
const GARAGE_MIN_WIDTH_KM := 0.038
## Share of a dense block's (wide enough) lots that are parking garages.
const GARAGE_SHARE_SOLID := 0.2
const GARAGE_SHARE_PERIMETER := 0.12
## Where a lot parks its cars: nowhere (on the street), behind its building
## or in front of it.
const PARKING_NONE := ""
const PARKING_REAR := "rear"
const PARKING_FRONT := "front"


## Where a block's lots keep parking: offices and stores out of the centre
## in front; shops, flats and a core block's offices behind (some blocks,
## drawn from the seed); houses and downtown towers on the street or in
## garages.
static func _parking_style(block: Dictionary, zone: String, density: int, profile: String, perimeter: bool, solid: bool) -> String:
	if solid:
		return PARKING_NONE
	# Works keep a yard for staff and lorries.
	if zone == "Industry":
		return PARKING_REAR
	if zone == "Residential" and density < 2:
		return PARKING_NONE
	var roll: float = float(posmod(hash([int(block.get("seed", 0)), "parking"]), 1000)) / 1000.0
	if perimeter:
		var share: float = {"Office": 0.85, "Commercial": 0.7, "Mixed": 0.35}.get(zone, 0.0)
		return PARKING_REAR if roll < share else PARKING_NONE
	if zone == "Office" or zone == "Commercial" and profile in [Character.GARDEN, Character.LARGE_PLOT]:
		return PARKING_FRONT
	if zone in ["Commercial", "Mixed"]:
		return PARKING_REAR if roll < 0.6 else PARKING_NONE
	if zone == "Residential" and density >= 2:
		return PARKING_REAR if roll < 0.4 else PARKING_NONE
	return PARKING_NONE


## A rectangle in a lot's own frame as a polygon in the world.
static func _lot_polygon(rect: Rect2, facing: int, local: Rect2, origin: Vector2, axis: Vector2, normal: Vector2) -> PackedVector2Array:
	var result := PackedVector2Array()
	for corner in [local.position, Vector2(local.end.x, local.position.y), local.end, Vector2(local.position.x, local.end.y)]:
		var point: Vector2 = _lot_to_block(rect, facing, corner)
		result.append(origin + axis * point.x + normal * point.y)
	return result


## The block behind its kerbs: each side with a street (block["fronts"]) is
## moved in by the street's half-width (less `less_km`: so far in from its
## centre line, as for the sidewalk's outer edge). Blocks without marks lose
## a local street's half-width all round.
## `less_by_side` (km), when given, is that amount for each side.
static func kerb_polygon(block: Dictionary, less_km: float = 0.0, less_by_side: PackedFloat32Array = PackedFloat32Array()) -> PackedVector2Array:
	var polygon: PackedVector2Array = block["polygon"]
	var fronts: PackedByteArray = block.get("fronts", PackedByteArray())
	var clockwise: bool = Geometry2D.is_polygon_clockwise(polygon)
	var counter: bool = _counter_clockwise(polygon)
	var result: PackedVector2Array = polygon
	for index in range(polygon.size()):
		var half: float = float(fronts[index]) * FRONT_UNIT_KM if fronts.size() == polygon.size() else half_width_m("Local", 1) * 0.001
		if half <= 0.0:
			continue
		half -= float(less_by_side[index]) if less_by_side.size() == polygon.size() else less_km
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


## The sidewalks along a block's streets, as polygons: on each fronted side
## the walk between its verge and the lots, and round each corner where two
## streets meet the corner paved out to the kerbs, so the crosswalks land on
## pavement.
static func walk_polygons(block: Dictionary) -> Array[PackedVector2Array]:
	var result: Array[PackedVector2Array] = []
	var polygon: PackedVector2Array = block["polygon"]
	var fronts: PackedByteArray = block.get("fronts", PackedByteArray())
	if polygon.size() < 3 or fronts.size() != polygon.size():
		return result
	# Each side's own street's sidewalk and verge (block["walks"], ["verges"];
	# a local street's on blocks marked before they were kept).
	var walks := PackedFloat32Array()
	var roadsides := PackedFloat32Array()
	var marked_walks: PackedFloat32Array = block.get("walks", PackedFloat32Array())
	var marked_verges: PackedFloat32Array = block.get("verges", PackedFloat32Array())
	for index in range(polygon.size()):
		var walk_m: float = marked_walks[index] if marked_walks.size() == polygon.size() else Section.sidewalk("Local")
		var verge_m: float = marked_verges[index] if marked_verges.size() == polygon.size() else Section.verge("Local")
		walks.append(walk_m * 0.001)
		roadsides.append((walk_m + verge_m) * 0.001)
	var outer: PackedVector2Array = kerb_polygon(block, 0.0, walks)
	var kerb: PackedVector2Array = kerb_polygon(block, 0.0, roadsides)
	if outer.size() < 3:
		return result
	var counter: bool = _counter_clockwise(polygon)
	for index in range(polygon.size()):
		var half: float = float(fronts[index]) * FRONT_UNIT_KM
		var walk_km: float = walks[index]
		var verge_km: float = roadsides[index] - walks[index]
		if half <= walk_km + verge_km or walk_km <= 0.0:
			continue
		var a: Vector2 = polygon[index]
		var b: Vector2 = polygon[(index + 1) % polygon.size()]
		if a.distance_to(b) < 0.0005:
			continue
		var along: Vector2 = (b - a).normalized()
		var inward: Vector2 = _inward(along, counter)
		# The land within the lots' line of the side's street, behind its verge.
		var strip := PackedVector2Array([a - along * half, b + along * half, b + along * half + inward * half, a - along * half + inward * half])
		for piece in Geometry2D.intersect_polygons(outer, strip):
			if piece.size() >= 3:
				result.append(piece)
		# The corner at its start, where the street before it meets it.
		var before: int = posmod(index - 1, polygon.size())
		var other: float = float(fronts[before]) * FRONT_UNIT_KM
		if kerb.size() >= 3 and other > walk_km + verge_km:
			var near: Vector2 = polygon[before]
			var turn: float = absf((a - near).normalized().dot(along))
			if turn < 0.9:
				var reach: float = maxf(half, other) - walk_km - verge_km
				var radius: float = Vector2(reach + verge_km, reach + CORNER_WALK_KM).length()
				var disc := PackedVector2Array()
				for step in range(20):
					disc.append(a + Vector2.from_angle(TAU * step / 20.0) * radius)
				for piece in Geometry2D.intersect_polygons(kerb, disc):
					if piece.size() >= 3:
						result.append(piece)
	return result


## Corners are paved this far (km) along the kerb past the cross street's.
const CORNER_WALK_KM := 0.005


## Land behind the sidewalks kept for widening (block["reserves"]): strips
## along the block's fronted sides, from the back of the sidewalk inward,
## clipped to the land behind the kerbs. Lawn; houses stand behind it.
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
## block["reserves"][i] is the land (m) that street leaves unused behind its
## sidewalk (StreetCrossSection.front; none on today's streets): lots run to
## the sidewalk, houses stand behind it. block["walks"][i] and ["verges"][i]
## are that street's sidewalk and verge (kerb included), in metres. Streets are the layout's open edges and `roads`
## ([polyline, half-width m, reserve m], such as the arterials around the
## district). Lots only front marked sides,
## so a side on water or open land gets none, and houses stand back from the
## kerb, not from the street's centre line.
static func mark_fronts(layout, roads: Array = []) -> void:
	var lines: Array = []
	var halves: Array = []
	var spares: Array = []
	var walks: Array = []
	var verges: Array = []
	for edge_id in range(layout.edges.size()):
		if layout.closed_edges.has(edge_id):
			continue
		var edge: Vector2 = layout.edges[edge_id]
		lines.append(layout.edge_paths.get(edge_id, PackedVector2Array([layout.nodes[int(edge.x)], layout.nodes[int(edge.y)]])))
		var section: String = Section.base_edge_section(layout, edge_id)
		halves.append(half_width_m(section))
		spares.append(Section.front(section))
		walks.append(Section.sidewalk(section))
		verges.append(Section.verge(section))
	for road in roads:
		lines.append(road[0])
		halves.append(float(road[1]))
		spares.append(float(road[2]) if road.size() > 2 else Section.front("Local", 1))
		walks.append(float(road[3]) if road.size() > 3 else Section.sidewalk("Local"))
		verges.append(float(road[4]) if road.size() > 4 else Section.verge("Local"))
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
		var side_walks := PackedFloat32Array()
		side_walks.resize(polygon.size())
		var side_verges := PackedFloat32Array()
		side_verges.resize(polygon.size())
		var nearby: Array = []
		var nearby_halves: Array = []
		var nearby_spares: Array = []
		var nearby_walks: Array = []
		var block_box: Rect2 = Geography._bounds(polygon)
		for index in range(lines.size()):
			if boxes[index].intersects(block_box):
				nearby.append(lines[index])
				nearby_halves.append(halves[index])
				nearby_spares.append(spares[index])
				nearby_walks.append(Vector2(walks[index], verges[index]))
		for index in range(polygon.size()):
			var a: Vector2 = polygon[index]
			var b: Vector2 = polygon[(index + 1) % polygon.size()]
			var hits := 0
			var half := 0.0
			var spare := 0.0
			var walk := Vector2.ZERO
			for share in [0.25, 0.5, 0.75]:
				var line: int = _near_line(a.lerp(b, share), nearby)
				if line >= 0:
					hits += 1
					if float(nearby_halves[line]) >= half:
						walk = nearby_walks[line] # the widest street's walk
					half = maxf(half, float(nearby_halves[line]))
					spare = maxf(spare, float(nearby_spares[line]))
			fronts[index] = clampi(ceili(half * 0.001 / FRONT_UNIT_KM), 1, 255) if hits >= 2 else 0
			reserves[index] = spare if hits >= 2 else 0.0
			side_walks[index] = walk.x if hits >= 2 else 0.0
			side_verges[index] = walk.y if hits >= 2 else 0.0
		block["fronts"] = fronts
		block["reserves"] = reserves
		block["walks"] = side_walks
		block["verges"] = side_verges
		layout.blocks[block_id] = block


## Centre line of a street to its lots, in metres: half its carriageway, the
## kerb and grass verge, and one sidewalk. `street`: a section id, or a road
## class with its lanes each way.
static func half_width_m(street: String, lanes: int = 1) -> float:
	return Section.carriageway(street, lanes) * 0.5 + Section.sidewalk(street, lanes) + Section.verge(street, lanes)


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
## The depth of the lots across a row-house block's end that hold a small
## apartment building.
const FLATS_END_KM := 0.022
## The depth of the lots across a row-house block's end that hold row
## houses facing its short street: just the house, no yard.
const ROWS_END_KM := 0.019
## The deepest lot a row house (or a row of shops) stands on.
const ROW_LOT_DEPTH_KM := 0.035
## Share of row houses with garages, and how far row houses stand behind
## the street's widening reserve: a car's length before a garage door.
const ROW_GARAGE_HOUSES := 0.5
const ROW_GARAGE_STEP_KM := 0.0057
## A row house keeps at least this back yard when set back, and its
## depth (_footprint's).
const ROW_GARAGE_REAR_KM := 0.002
const ROW_HOUSE_MIN_DEPTH_KM := 0.010
const ROW_HOUSE_MAX_DEPTH_KM := 0.013
## Share of row houses without garages out of line with their row, and
## how far (km).
const ROW_ODD_SHARE := 0.12
const ROW_ODD_KM := Vector2(0.001, 0.002)
## Lot widths along a perimeter block's sides: narrow fronts beside long
## ones, so its buildings are slim and wide, not all square.
const PERIMETER_WIDTH_SHARES := [0.55, 0.8, 1.0, 1.3, 1.7, 2.1]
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
static func lot_rects(bounds: Rect2, profile: String, lot_width: float = -1.0, vary_seed: int = -1, end_styles: Array = [], perimeter_depth: float = -1.0, shares: Array = LOT_WIDTH_SHARES, row_insets: Vector2 = Vector2.ZERO) -> Array:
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
	# A perimeter block lines its ends with buildings as deep as its wings.
	var perimeter: bool = perimeter_depth > 0.0 and rows == 2 and not courtyard and not large
	if perimeter:
		end_depth = minf(perimeter_depth, lot_depth)
		ends = bounds.size.x >= 2.0 * end_depth + PERIMETER_MIDDLE_KM
	var styled: bool = ends and not courtyard and not perimeter and end_styles.size() == 2
	var lined: Array = [ends, ends]
	var depths: Array = [end_depth, end_depth]
	if styled:
		lined = [end_styles[0] != END_OPEN, end_styles[1] != END_OPEN]
		# Across the end, lots only as deep as their building (and a row
		# house's small yard), so the long rows run on to their back walls.
		for side in range(2):
			if end_styles[side] == END_FLATS:
				depths[side] = minf(FLATS_END_KM, end_depth)
			elif end_styles[side] == END_ROWS:
				depths[side] = minf(ROWS_END_KM, end_depth)
	var x0: float = bounds.position.x + (float(depths[0]) if lined[0] else 0.0)
	var x1: float = bounds.end.x - (float(depths[1]) if lined[1] else 0.0)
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
				widths.append(lot_width * float(shares[rng.randi() % shares.size()]))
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
		var count: int = clampi(roundi(height / lot_width), 2, 60) if courtyard else (clampi(roundi(height / lot_width), 1, 60) if perimeter else (clampi(roundi(height / (4.0 * lot_width)), 2, 3) if height >= 4.0 * lot_width else 1))
		for side in range(2):
			if not lined[side]:
				continue
			# End rows split the run between the long rows' front lines
			# (row_insets), the corner lots taking what is left as side yards.
			var run_from: float = bounds.position.y
			var run: float = height
			if styled and end_styles[side] == END_ROWS:
				run_from += row_insets.x
				run -= row_insets.x + row_insets.y
			if styled:
				count = clampi(roundi(run / lot_width), 2, 60) if end_styles[side] == END_ROWS else clampi(roundi(height / (4.0 * lot_width)), 2, 4)
			for index in range(count):
				var y: float = run_from + run * float(index) / float(count)
				var y_end: float = run_from + run * float(index + 1) / float(count)
				if index == 0:
					y = bounds.position.y
				if index == count - 1:
					y_end = bounds.end.y
				var x: float = bounds.position.x if side == 0 else x1
				result.append([Rect2(Vector2(x, y), Vector2(float(depths[side]), y_end - y)), 2 + side])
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
	elif zone == "Residential" and density <= 1:
		# Row houses: about as deep as they are wide (San Francisco's
		# Sunset), from the same draw.
		depth = remap(depth, .015, .020, ROW_HOUSE_MIN_DEPTH_KM, ROW_HOUSE_MAX_DEPTH_KM)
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
