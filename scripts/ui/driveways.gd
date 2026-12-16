extends RefCounted
## Driveways of detached houses: a paved drive from the street to the
## house's garage, where its residents park. The garage stands beside the
## house in its wider side yard where there is room, else it is the house's
## end, its door in the front wall. The City view paves the drives, draws
## the garages and their doors; ParkedCars parks cars on the drives (as a
## lot's stalls, the drive the way in) and keeps the kerb in front clear.

const Massing = preload("res://scripts/ui/building_massing.gd")

## A one-car drive and garage (m wide); two cars' where the side yard has
## room for this.
const SINGLE_M := 3.2
## A row house's drive (m wide), and how far it keeps from its party wall.
const ROW_M := 2.8
const ROW_INSET_M := 0.15
const DOUBLE_M := 5.8
## A garage's depth (m), how far its front stands behind the house's, and
## the room kept from the lot's edge (m).
const GARAGE_DEEP_M := 6.5
const GARAGE_STEP_M := 0.8
const LOT_EDGE_M := 0.4
## A car on the drive: its length and the room before the garage door (m).
const CAR_M := 5.5
const DOOR_GAP_M := 0.15
## A kerb bay is left out when its middle is nearer a drive's edge than
## this (m): half a parked car, which may stand right up to the drive.
const KERB_CLEAR_M := 2.75
## A drive's mouth is at most this far (m) from its block's edge (the
## street's middle: an arterial's is further off).
const STREET_REACH_M := 25.0

static var _laid_out: Dictionary = {} # signature -> drives


## A district's drives: [{record id, polygon (km), garage (km rectangle, or
## empty: the house's end), door: [a, b] (km, the garage door's ends),
## spots: [[centre km, direction toward the street (unit)]], entrance: {at
## (km, the drive's mouth at the block's edge), out (unit), reach (m, to
## the block's edge), clear (m, half the kerb kept clear)}}].
static func for_neighborhood(neighborhood) -> Array:
	var signature: Array = [neighborhood.id]
	for record in neighborhood.buildings:
		if _has_drive(record):
			signature.append([record.id, record.footprints])
	var key: int = hash(signature)
	if _laid_out.has(key):
		return _laid_out[key]
	if _laid_out.size() > 256:
		_laid_out.clear()
	var result: Array = []
	var layout = neighborhood.street_layout
	for record in neighborhood.buildings:
		if not _has_drive(record):
			continue
		var block_id: int = int(record.get("block_id", -1))
		var outline: PackedVector2Array = layout.blocks[block_id].polygon if layout != null and block_id >= 0 and block_id < layout.blocks.size() else PackedVector2Array()
		var drive: Dictionary = _drive(record, outline)
		if not drive.is_empty():
			result.append(drive)
	_laid_out[key] = result
	return result


## Detached houses, and row houses built with garages (ParcelGeometry's
## drive_side).
static func _has_drive(record: Dictionary) -> bool:
	if record.state != "Complete" or record.footprints.size() != 1:
		return false
	match String(record.get("type", "")):
		"Detached house": return true
		"Row house": return Vector2(record.get("drive_side", Vector2.ZERO)) != Vector2.ZERO
	return false


## A house's drive and garage, or {} if its lot has no room for one.
static func _drive(record: Dictionary, outline: PackedVector2Array) -> Dictionary:
	var back: Vector2 = Vector2(record.get("lot_back", Vector2.ZERO))
	var lot: PackedVector2Array = record.get("parcel", PackedVector2Array())
	if back == Vector2.ZERO or lot.size() < 3:
		return {}
	back = back.normalized()
	var side: Vector2 = back.orthogonal()
	var footprint: PackedVector2Array = record.footprints[0]
	# The lot's frame, in metres: x along the street, y away from it.
	var anchor: Vector2 = footprint[0]
	var to_world := func(x: float, y: float) -> Vector2: return anchor + (side * x + back * y) * 0.001
	# (The world's coordinates are too large for Geometry2D's tests: they
	# are made in this frame.)
	var to_local := func(point: Vector2) -> Vector2: return Vector2((point - anchor).dot(side), (point - anchor).dot(back)) * 1000.0
	var lot_local := PackedVector2Array(Array(lot).map(to_local))
	var inside := func(x: float, y: float) -> bool: return Geometry2D.is_point_in_polygon(Vector2(x, y), lot_local)
	# The side yards: how far the lot reaches beside the house, along the
	# garage's depth.
	var house := Rect2(to_local.call(footprint[0]), Vector2.ZERO)
	for point in footprint:
		house = house.expand(to_local.call(point))
	var garage_front: float = house.position.y + GARAGE_STEP_M
	var garage_back: float = minf(garage_front + GARAGE_DEEP_M, house.end.y)
	var room := func(edge: float, way: float) -> float:
		var reach := 0.0
		while reach < DOUBLE_M + LOT_EDGE_M + 0.5:
			var x: float = edge + way * (reach + 0.25)
			if not (inside.call(x, garage_front - 1.0) and inside.call(x, garage_back)):
				break
			reach += 0.25
		return reach
	var rng := RandomNumberGenerator.new()
	rng.seed = hash([String(record.id), "drive"])
	var left: float = room.call(house.position.x, -1.0)
	var right: float = room.call(house.end.x, 1.0)
	var way: float = -1.0 if left > right or left == right and rng.randf() < 0.5 else 1.0
	var yard: float = maxf(left, right) - LOT_EDGE_M
	var row: bool = record.get("type", "") == "Row house"
	if row:
		# In the end of the house its neighbour's drive is by.
		way = signf(Vector2(record.drive_side).dot(side))
		yard = 0.0
	var width: float
	var x0: float # the drive's side by the house
	var garage := PackedVector2Array()
	var door_y: float
	if yard >= SINGLE_M and garage_back - garage_front >= 4.5:
		# Beside the house, its wall against the house's.
		width = DOUBLE_M if yard >= DOUBLE_M and rng.randf() < 0.6 else SINGLE_M
		x0 = house.end.x if way > 0.0 else house.position.x
		var x1: float = x0 + way * width
		for corner in [Vector2(x0, garage_front), Vector2(x1, garage_front), Vector2(x1, garage_back), Vector2(x0, garage_back)]:
			garage.append(to_world.call(corner.x, corner.y))
		if way < 0.0:
			garage.reverse()
		door_y = garage_front
	else:
		# The house's end is its garage.
		width = ROW_M if row else SINGLE_M
		if house.size.x < width + (2.5 if row else 4.0):
			return {}
		var inset: float = ROW_INSET_M if row else 0.3
		x0 = house.end.x - inset if way > 0.0 else house.position.x + inset
		way = -way
		door_y = house.position.y
	var middle_x: float = x0 + way * width * 0.5
	# Out from the door to the lot's front.
	var front: float = door_y
	while front > door_y - 60.0 and inside.call(middle_x, front - 0.25):
		front -= 0.25
	while front > door_y - 60.0 and inside.call(middle_x, front - 0.05):
		front -= 0.05
	var length: float = door_y - front
	if length < 1.0:
		return {}
	var a: float = minf(x0, x0 + way * width)
	var b: float = maxf(x0, x0 + way * width)
	var polygon := PackedVector2Array([to_world.call(a, front - 0.05), to_world.call(b, front - 0.05), to_world.call(b, door_y), to_world.call(a, door_y)])
	var door := [to_world.call(a + 0.35, door_y), to_world.call(b - 0.35, door_y)]
	# Cars nose in, one a lane, against the garage door.
	var spots: Array = []
	if length >= CAR_M + DOOR_GAP_M - 0.06:
		var lanes: int = 2 if width >= DOUBLE_M else 1
		for lane in range(lanes):
			var x: float = a + width * (lane + 0.5) / lanes
			spots.append([to_world.call(x, door_y - DOOR_GAP_M - CAR_M * 0.5), -back])
	var at: Vector2 = to_world.call(middle_x, front)
	# Across what lies between the lot and the block's edge (a strip kept
	# for widening the street), straight out.
	var reach := 0.0
	if outline.size() >= 3:
		reach = INF
		var edge := PackedVector2Array(Array(outline).map(to_local))
		var mouth := Vector2(middle_x, front)
		for index in range(edge.size()):
			var hit: Variant = Geometry2D.segment_intersects_segment(mouth, mouth - Vector2(0.0, STREET_REACH_M), edge[index], edge[(index + 1) % edge.size()])
			if hit != null:
				reach = minf(reach, mouth.distance_to(hit))
		if reach == INF:
			return {} # not on a street
	return {"record": record.id, "polygon": polygon, "garage": garage, "door": door, "spots": spots, "width": width,
		"entrance": {"at": at, "out": -back, "reach": reach, "clear": width * 0.5 + KERB_CLEAR_M}}
