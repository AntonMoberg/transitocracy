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
## (a set-back storey or tower, a shade lighter), or "deck" and "gap" for a
## parking garage's floors and the open storeys between them.

const HOUSES := ["Detached house", "Row house"]
const GARAGE := "Parking garage"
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
	if floors <= 2 or type in HOUSES:
		for footprint in footprints:
			result.append(_mass(footprint, 0.0, height, "body"))
		return result
	if floors <= 6:
		var mid_floors: int = maxi(2, floors + int(MID_STEPS[rng.randi() % MID_STEPS.size()]))
		var set_back: bool = mid_floors >= 3 and rng.randf() < 0.35
		for footprint in footprints:
			var body_top: float = float(mid_floors - (1 if set_back else 0)) * floor_m
			result.append(_mass(footprint, 0.0, body_top, "body"))
			if set_back:
				var upper: PackedVector2Array = inset(footprint, 0.0025)
				if upper.is_empty():
					result[-1].top = float(mid_floors) * floor_m
				else:
					result.append(_mass(upper, body_top, float(mid_floors) * floor_m, "top"))
		return result
	var tall: float = float(floors) * floor_m * float(TALL_SHARES[rng.randi() % TALL_SHARES.size()])
	var style: float = rng.randf()
	for footprint in footprints:
		if style < 0.4:
			# A tower on a podium of two to four floors; slimmer, so taller.
			var podium: float = float(rng.randi_range(2, 4)) * floor_m
			var tower: PackedVector2Array = inset(footprint, rng.randf_range(0.003, 0.006))
			if tower.is_empty():
				result.append(_mass(footprint, 0.0, tall, "body"))
				continue
			result.append(_mass(footprint, 0.0, podium, "body"))
			result.append(_mass(tower, podium, maxf(podium + 2.0 * floor_m, tall * 1.2), "top"))
		elif style < 0.6:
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
