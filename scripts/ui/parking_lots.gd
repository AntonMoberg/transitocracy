extends RefCounted
## Surface parking lots, laid out a block at a time: the parking of a block's
## lots (behind its shops and flats, a core block's courtyard, an office
## park's front) is joined into one paved area, and stalls are laid over it
## on one grid along the block's street, rows back to back with an aisle
## between pairs. The City view paves the areas and paints the stall lines;
## ParkedCars parks the simulation's cars in the stalls.

## Stall size (m), the aisle between pairs of rows and the margin kept from
## the lot's edge.
const STALL_DEPTH_M := 5.0
const STALL_WIDTH_M := 2.6
const AISLE_M := 6.5
const EDGE_M := 0.6
## Lots' pieces are grown this much (km) before they are joined, so lots that
## only touch become one.
const JOIN_KM := 0.0003


## A district's lots: [{polygon (km), axis, home, stalls: [[centre km,
## direction across the stall (unit)], ...], lines: [[a km, b km], ...]}].
## `home` lots belong to flats (residents park there); the others to shops
## and offices (workers and shoppers do).
static func for_neighborhood(neighborhood) -> Array:
	var groups: Dictionary = {}
	for record in neighborhood.buildings:
		if record.state != "Complete" or record.get("parking", []).is_empty():
			continue
		var key: int = int(record.block_id)
		if not groups.has(key):
			groups[key] = {"pieces": [], "axis": Vector2(record.get("parking_axis", Vector2.RIGHT)), "home": 0, "work": 0, "footprints": []}
		var group: Dictionary = groups[key]
		group.pieces.append_array(record.parking)
		group["home" if record.zone == "Residential" else "work"] += 1
	if groups.is_empty():
		return []
	# Buildings the joined areas must not reach over.
	for record in neighborhood.buildings:
		if groups.has(int(record.block_id)) and record.state != "Planned":
			groups[int(record.block_id)].footprints.append_array(record.footprints)
	var result: Array = []
	for key in groups:
		var group: Dictionary = groups[key]
		for area in _join(group.pieces):
			var lot: Dictionary = {"polygon": area, "axis": group.axis.normalized(), "home": group.home > group.work, "stalls": [], "lines": []}
			_stalls(lot, group.footprints)
			result.append(lot)
	return result


## The pieces joined where they touch, near the first piece's corner: the
## world's coordinates are too large for the joins' precision.
static func _join(pieces: Array) -> Array:
	var anchor: Vector2 = pieces[0][0]
	var areas: Array = []
	for piece in pieces:
		var local := PackedVector2Array()
		for point in piece:
			local.append((point - anchor) * 1000.0)
		for grown in Geometry2D.offset_polygon(local, JOIN_KM * 1000.0, Geometry2D.JOIN_MITER):
			var merged: PackedVector2Array = grown
			var kept: Array = []
			for area in areas:
				var joined: Array = Geometry2D.merge_polygons(merged, area)
				var outer: Array = joined.filter(func(polygon: PackedVector2Array) -> bool: return not Geometry2D.is_polygon_clockwise(polygon))
				if outer.size() == 1:
					merged = outer[0]
				else:
					kept.append(area)
			kept.append(merged)
			areas = kept
	var result: Array = []
	for area in areas:
		var world := PackedVector2Array()
		for point in area:
			world.append(anchor + point / 1000.0)
		result.append(world)
	return result


## Stalls over the lot: rows along its axis from its street side, two rows
## back to back between aisles; only whole stalls inside it and clear of
## buildings.
static func _stalls(lot: Dictionary, footprints: Array) -> void:
	var polygon: PackedVector2Array = lot.polygon
	var u: Vector2 = lot.axis
	var v: Vector2 = u.orthogonal()
	var anchor: Vector2 = polygon[0]
	var low := Vector2(INF, INF)
	var high := Vector2(-INF, -INF)
	for point in polygon:
		var local := Vector2((point - anchor).dot(u), (point - anchor).dot(v)) * 1000.0
		low = low.min(local)
		high = high.max(local)
	var to_world := func(x: float, y: float) -> Vector2: return anchor + (u * x + v * y) / 1000.0
	var near_box: Rect2 = Rect2(anchor, Vector2.ZERO)
	for point in polygon:
		near_box = near_box.expand(point)
	var nearby: Array = footprints.filter(func(footprint: PackedVector2Array) -> bool:
		var box := Rect2(footprint[0], Vector2.ZERO)
		for point in footprint:
			box = box.expand(point)
		return box.intersects(near_box))
	var y: float = low.y + EDGE_M
	var facing := 1.0 # +1: the row's aisle is after it, -1: before it
	while y + STALL_DEPTH_M <= high.y - EDGE_M * 0.5:
		var x: float = low.x + EDGE_M
		var run_start := -1.0
		while x + STALL_WIDTH_M <= high.x - EDGE_M + 0.01:
			var corners: Array = [to_world.call(x + 0.2, y + 0.2), to_world.call(x + STALL_WIDTH_M - 0.2, y + 0.2), to_world.call(x + STALL_WIDTH_M - 0.2, y + STALL_DEPTH_M - 0.2), to_world.call(x + 0.2, y + STALL_DEPTH_M - 0.2)]
			var fits: bool = corners.all(func(corner: Vector2) -> bool: return Geometry2D.is_point_in_polygon(corner, polygon))
			if fits:
				var outline := PackedVector2Array(corners)
				fits = not nearby.any(func(footprint: PackedVector2Array) -> bool: return not Geometry2D.intersect_polygons(footprint, outline).is_empty())
			if fits:
				lot.stalls.append([to_world.call(x + STALL_WIDTH_M * 0.5, y + STALL_DEPTH_M * 0.5), v * facing])
				lot.lines.append([to_world.call(x, y), to_world.call(x, y + STALL_DEPTH_M)])
				if run_start < 0.0:
					run_start = x
			elif run_start >= 0.0:
				lot.lines.append([to_world.call(x, y), to_world.call(x, y + STALL_DEPTH_M)])
				run_start = -1.0
			x += STALL_WIDTH_M
		if run_start >= 0.0:
			lot.lines.append([to_world.call(x, y), to_world.call(x, y + STALL_DEPTH_M)])
		# A row along the lot's edge, the aisle, then rows back to back with
		# an aisle after each pair.
		y += STALL_DEPTH_M
		if facing > 0.0:
			y += AISLE_M
		facing = -facing
