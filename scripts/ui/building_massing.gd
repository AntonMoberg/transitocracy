extends RefCounted
## The shapes a building is drawn as in the City view: its footprints raised
## to its height, varied lot by lot so a block reads as many buildings rather
## than one bar. Houses keep their footprint and height. Mid-rise buildings
## stand a floor lower or higher than their neighbours, some with a top floor
## set back. Tall ones are slabs of varied height, or towers on a podium, or
## stepped back as they rise. The variation is visual only: the simulation
## counts homes and jobs from the building's floors.
##
## A mass is {polygon (km), bottom (m), top (m), part}: part "body", "top"
## (a set-back storey or tower, a shade lighter), "gable" (a pitched roof
## over a rectangle, its ridge at top along its longer side), or "deck"
## and "gap" for a parking garage's floors and the open storeys between
## them.

const HOUSES := ["Detached house", "Row house"]
const GARAGE := "Parking garage"
const INDUSTRY := "Industry"
## A garage storey: a concrete parapet, then the open deck above it.
const DECK_M := 3.1
const PARAPET_M := 1.0
## Its columns: this thick, a parking bay or two apart.
const COLUMN_M := 0.6
const COLUMN_BAY_M := 8.0
## Floors a mid-rise building gains or loses (drawn evenly from these): now
## and then a taller neighbour stands out of the row.
const MID_STEPS := [-1, -1, 0, 0, 1, 1, 2, 3]
## Tall buildings' heights as shares of their floors (about 1 on average).
const TALL_SHARES := [0.6, 0.75, 0.9, 1.0, 1.0, 1.15, 1.35, 1.8]


static func masses(record: Dictionary, floor_m: float) -> Array:
	var result: Array = []
	var floors: int = int(record.get("floors", 1))
	var footprints: Array = record.get("footprints", [])
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(String(record.get("id", "")))
	var type: String = String(record.get("type", ""))
	if type == GARAGE:
		for footprint in footprints:
			_garage(result, footprint, floors)
		return result
	var height: float = maxf(4.0, float(floors) * floor_m)
	if type == INDUSTRY:
		# A tall shed, some with a low office at one end.
		for footprint in footprints:
			var shed: float = rng.randf_range(7.0, 10.0) + float(floors - 1) * 3.0
			var frame: Dictionary = _frame(footprint)
			if frame.is_empty() or rng.randf() < 0.4:
				result.append(_mass(footprint, 0.0, shed, "body"))
				continue
			var cut: float = rng.randf_range(0.15, 0.25)
			var at_start: bool = rng.randf() < 0.5
			result.append(_mass(_part(frame, cut if at_start else 0.0, 1.0 if at_start else 1.0 - cut, 0.0, 1.0), 0.0, shed, "body"))
			result.append(_mass(_part(frame, 0.0 if at_start else 1.0 - cut, cut if at_start else 1.0, 0.0, 1.0), 0.0, 4.0 + float(floors) * 3.3, "top"))
		return result
	if type == "Detached house":
		# A pitched roof over the house, its ridge along its length.
		for footprint in footprints:
			result.append(_mass(footprint, 0.0, height, "body"))
			if not _frame(footprint).is_empty():
				var roof: Dictionary = _mass(footprint, height, height + rng.randf_range(2.0, 3.2), "gable")
				result.append(roof)
		return result
	if floors <= 2 or type in HOUSES:
		for footprint in footprints:
			result.append(_mass(footprint, 0.0, height, "body"))
		return result
	if floors <= 6:
		var mid_floors: int = maxi(2, floors + int(MID_STEPS[rng.randi() % MID_STEPS.size()]))
		var style: float = rng.randf()
		var top_m: float = float(mid_floors) * floor_m
		for footprint in footprints:
			var frame: Dictionary = _frame(footprint)
			if style < 0.3 and mid_floors >= 3:
				# The top floor set back.
				var body_top: float = top_m - floor_m
				var upper: PackedVector2Array = inset(footprint, 0.0025)
				result.append(_mass(footprint, 0.0, body_top if not upper.is_empty() else top_m, "body"))
				if not upper.is_empty():
					result.append(_mass(upper, body_top, top_m, "top"))
			elif style < 0.55 and not frame.is_empty():
				# Two buildings in one: a part a floor or two taller.
				var cut: float = rng.randf_range(0.35, 0.65)
				var other: float = top_m + float(rng.randi_range(1, 2)) * floor_m * (1.0 if rng.randf() < 0.5 else -1.0)
				result.append(_mass(_part(frame, 0.0, cut, 0.0, 1.0), 0.0, top_m, "body"))
				result.append(_mass(_part(frame, cut, 1.0, 0.0, 1.0), 0.0, maxf(2.0 * floor_m, other), "body"))
			elif style < 0.72 and not frame.is_empty():
				# An L: one corner a lower wing.
				var nu: float = rng.randf_range(0.35, 0.55)
				var nv: float = rng.randf_range(0.35, 0.55)
				var at_u: bool = rng.randf() < 0.5
				var at_v: bool = rng.randf() < 0.5
				var u0: float = 0.0 if at_u else 1.0 - nu
				var v0: float = 0.0 if at_v else 1.0 - nv
				var low: float = maxf(floor_m * 1.5, top_m - float(rng.randi_range(1, 3)) * floor_m)
				result.append(_mass(_part(frame, u0, u0 + nu, v0, v0 + nv), 0.0, low, "body"))
				result.append(_mass(_part(frame, 1.0 - nu if at_u else 0.0, 1.0 if at_u else nu, v0, v0 + nv), 0.0, top_m, "body"))
				result.append(_mass(_part(frame, 0.0, 1.0, 1.0 - nv if at_v else 0.0, 1.0 if at_v else nv), 0.0, top_m, "body"))
			else:
				result.append(_mass(footprint, 0.0, top_m, "body"))
		return result
	var tall: float = float(floors) * floor_m * float(TALL_SHARES[rng.randi() % TALL_SHARES.size()])
	var style: float = rng.randf()
	for footprint in footprints:
		var frame: Dictionary = _frame(footprint)
		if style < 0.35:
			# A tower on a podium of two to four floors; slimmer, so taller.
			var podium: float = float(rng.randi_range(2, 4)) * floor_m
			var tower: PackedVector2Array = inset(footprint, rng.randf_range(0.003, 0.006))
			if tower.is_empty():
				result.append(_mass(footprint, 0.0, tall, "body"))
				continue
			result.append(_mass(footprint, 0.0, podium, "body"))
			result.append(_mass(tower, podium, maxf(podium + 2.0 * floor_m, tall * 1.2), "top"))
		elif style < 0.5 and not frame.is_empty():
			# A slab beside a lower block.
			var cut: float = rng.randf_range(0.4, 0.65)
			result.append(_mass(_part(frame, 0.0, cut, 0.0, 1.0), 0.0, tall * 1.15, "body"))
			result.append(_mass(_part(frame, cut, 1.0, 0.0, 1.0), 0.0, maxf(3.0 * floor_m, tall * rng.randf_range(0.35, 0.6)), "body"))
		elif style < 0.65:
			# Stepped back in three tiers as it rises.
			var bottom := 0.0
			var shape: PackedVector2Array = footprint
			for tier in range(3):
				var top: float = tall * [0.5, 0.8, 1.05][tier]
				result.append(_mass(shape, bottom, top, "body" if tier == 0 else "top"))
				var next: PackedVector2Array = inset(shape, 0.003)
				if next.is_empty():
					result[-1].top = tall
					break
				shape = next
				bottom = top
		else:
			result.append(_mass(footprint, 0.0, tall, "body"))
	return result


## A footprint that is a rectangle as {origin, u, v} (its sides from its
## first corner), or {} for any other shape.
static func _frame(polygon: PackedVector2Array) -> Dictionary:
	if polygon.size() != 4:
		return {}
	var u: Vector2 = polygon[1] - polygon[0]
	var v: Vector2 = polygon[3] - polygon[0]
	# Within float precision at the world's coordinates (some 10 cm).
	if u.length() < 0.001 or v.length() < 0.001 or absf(u.normalized().dot(v.normalized())) > 0.05 or polygon[2].distance_to(polygon[0] + u + v) > 0.0005:
		return {}
	return {"origin": polygon[0], "u": u, "v": v}


## The part of a rectangle between shares u0..u1 and v0..v1 of its sides.
static func _part(frame: Dictionary, u0: float, u1: float, v0: float, v1: float) -> PackedVector2Array:
	var o: Vector2 = frame.origin
	var u: Vector2 = frame.u
	var v: Vector2 = frame.v
	return PackedVector2Array([o + u * u0 + v * v0, o + u * u1 + v * v0, o + u * u1 + v * v1, o + u * u0 + v * v1])


static func _mass(polygon: PackedVector2Array, bottom: float, top: float, part: String) -> Dictionary:
	return {"polygon": polygon, "bottom": bottom, "top": maxf(top, bottom + 1.0), "part": part}


## A garage's storeys: parapets and the open decks between them, set back a
## little, so it reads as a car park and not as offices.
static func _garage(result: Array, footprint: PackedVector2Array, floors: int) -> void:
	var open: PackedVector2Array = inset(footprint, 0.0006)
	if open.is_empty():
		open = footprint
	for floor_index in range(floors):
		var base: float = float(floor_index) * DECK_M
		if floor_index > 0:
			result.append(_mass(open, base - (DECK_M - PARAPET_M), base, "gap"))
		result.append(_mass(footprint, base, base + PARAPET_M, "deck"))
	# Columns along the open storeys' edges, a bay apart.
	var top: float = float(floors - 1) * DECK_M
	if top <= 0.0:
		return
	for index in range(open.size()):
		var a: Vector2 = open[index]
		var b: Vector2 = open[(index + 1) % open.size()]
		var length_m: float = a.distance_to(b) * 1000.0
		var along: Vector2 = (b - a).normalized()
		var count: int = maxi(1, ceili(length_m / COLUMN_BAY_M))
		for step in range(count):
			var at: Vector2 = a.lerp(b, float(step) / float(count))
			var half_u: Vector2 = along * COLUMN_M * 0.0005
			var half_v: Vector2 = along.orthogonal() * COLUMN_M * 0.0005
			var column := PackedVector2Array([at - half_u - half_v, at + half_u - half_v, at + half_u + half_v, at - half_u + half_v])
			result.append(_mass(column, PARAPET_M, top, "deck"))


## `polygon` moved in by `distance_km` on every side, or empty when little
## would be left (under a third of it). Computed near the origin: the
## world's coordinates are too large for the offset's precision.
static func inset(polygon: PackedVector2Array, distance_km: float) -> PackedVector2Array:
	if polygon.size() < 3:
		return PackedVector2Array()
	var anchor: Vector2 = polygon[0]
	var local := PackedVector2Array()
	for point in polygon:
		local.append((point - anchor) * 1000.0)
	var area: float = absf(_area(local))
	var best := PackedVector2Array()
	var best_area := 0.0
	for piece in Geometry2D.offset_polygon(local, -distance_km * 1000.0, Geometry2D.JOIN_MITER):
		# Moving a simple outline in leaves no holes: the largest piece.
		var piece_area: float = absf(_area(piece))
		if piece_area > best_area:
			best = piece
			best_area = piece_area
	if best.is_empty() or best_area < area / 3.0:
		return PackedVector2Array()
	var result := PackedVector2Array()
	for point in best:
		result.append(anchor + point / 1000.0)
	return result


static func _area(polygon: PackedVector2Array) -> float:
	var twice := 0.0
	for index in range(polygon.size()):
		twice += polygon[index].cross(polygon[(index + 1) % polygon.size()])
	return twice * 0.5
