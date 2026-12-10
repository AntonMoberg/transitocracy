extends RefCounted
## Traces land outlines and coastlines of the generated provinces from the
## continentalness field (scripts/world/world_field.gd) by marching squares on
## a lattice aligned to world coordinates, so a coast traced before the world
## grows is traced identically afterwards.

const Provinces = preload("res://scripts/world/province_grid.gd")
const STEP_KM := 0.5
const OUTSIDE := -1.0


## Returns {"land": Array[PackedVector2Array] (outer loops, counter-clockwise
## in screen space is not assumed: use "holes" for the opposite winding),
## "holes": Array[PackedVector2Array], "coasts": Array[PackedVector2Array]}.
## Provinces outside `provinces` count as unexplored: their edge bounds the
## land but is not a coast.
static func trace(field, provinces: Array[Vector2i]) -> Dictionary:
	var box := Rect2()
	for index in range(provinces.size()):
		var province_box: Rect2 = Provinces.bounds(field.seed_value, provinces[index])
		box = province_box if index == 0 else box.merge(province_box)
	var x0: int = floori(box.position.x / STEP_KM) - 1
	var y0: int = floori(box.position.y / STEP_KM) - 1
	var w: int = ceili(box.end.x / STEP_KM) + 2 - x0
	var h: int = ceili(box.end.y / STEP_KM) + 2 - y0
	var inside := PackedByteArray()
	inside.resize(w * h)
	for grid in provinces:
		var cell: PackedVector2Array = Provinces.polygon(field.seed_value, grid)
		var cell_box: Rect2 = Provinces.bounds(field.seed_value, grid)
		for y in range(maxi(1, floori(cell_box.position.y / STEP_KM) - y0), mini(h - 1, ceili(cell_box.end.y / STEP_KM) - y0 + 1)):
			for x in range(maxi(1, floori(cell_box.position.x / STEP_KM) - x0), mini(w - 1, ceili(cell_box.end.x / STEP_KM) - x0 + 1)):
				if Geometry2D.is_point_in_polygon(Vector2(x + x0, y + y0) * STEP_KM, cell):
					inside[y * w + x] = 1
	var values := PackedFloat32Array()
	values.resize(w * h)
	values.fill(OUTSIDE)
	for id in range(w * h):
		if inside[id] == 1:
			var value: float = field.continentalness(Vector2(id % w + x0, id / w + y0) * STEP_KM)
			# Keep the sign but never exactly zero, so every crossing is clean.
			values[id] = value if absf(value) > 0.000001 else 0.000001
	return _march(values, inside, w, h, Vector2i(x0, y0))


static func _march(values: PackedFloat32Array, inside: PackedByteArray, w: int, h: int, lattice: Vector2i) -> Dictionary:
	# Edge keys: horizontal edge from (x, y) to (x + 1, y) is 2 * id, vertical
	# edge from (x, y) to (x, y + 1) is 2 * id + 1, with id = y * w + x.
	var points: Dictionary = {}
	var coast_edges: Dictionary = {}
	var next_edge: Dictionary = {}
	for y in range(h - 1):
		for x in range(w - 1):
			var corners := [y * w + x, y * w + x + 1, (y + 1) * w + x + 1, (y + 1) * w + x]
			var land := [values[corners[0]] > 0.0, values[corners[1]] > 0.0, values[corners[2]] > 0.0, values[corners[3]] > 0.0]
			if land[0] == land[1] and land[1] == land[2] and land[2] == land[3]:
				continue
			# Walk the cell's edges in order p0→p1→p2→p3→p0.
			var edges := [2 * corners[0], 2 * corners[1] + 1, 2 * corners[3], 2 * corners[0] + 1]
			var exits: Array[int] = []   # land → sea along the walk
			var entries: Array[int] = [] # sea → land
			for side in range(4):
				var a: int = corners[side]
				var b: int = corners[(side + 1) % 4]
				if land[side] == land[(side + 1) % 4]:
					continue
				var key: int = edges[side]
				if not points.has(key):
					# Interpolate in global lattice units from the lower corner, so a
					# point is bit-identical whichever trace or cell computes it.
					var low: int = mini(a, b)
					var high: int = maxi(a, b)
					var t: float = values[low] / (values[low] - values[high])
					var base := Vector2i(low % w + lattice.x, low / w + lattice.y)
					var along := Vector2(1.0, 0.0) if high == low + 1 else Vector2(0.0, 1.0)
					points[key] = (Vector2(base) + along * t) * STEP_KM
					if inside[a] == 1 and inside[b] == 1:
						coast_edges[key] = true
				if land[side]:
					exits.append(side)
				else:
					entries.append(side)
			# Each exit joins an entry: the one before it along the walk, or after
			# it when the cell's centre is land (saddles).
			var center_land: bool = (values[corners[0]] + values[corners[1]] + values[corners[2]] + values[corners[3]]) > 0.0
			for exit in exits:
				var best := -1
				for step in range(1, 4):
					var side: int = posmod(exit + step if center_land else exit - step, 4)
					if side in entries:
						best = side
						break
				next_edge[edges[exit]] = edges[best]
	var loops: Array[PackedVector2Array] = []
	var loop_coast: Array = []
	var used: Dictionary = {}
	for start in next_edge:
		if used.has(start):
			continue
		var loop := PackedVector2Array()
		var flags: Array[bool] = []
		var key: int = start
		while not used.has(key):
			used[key] = true
			loop.append(points[key])
			flags.append(coast_edges.has(key))
			key = next_edge.get(key, start)
		loops.append(loop)
		loop_coast.append(flags)
	var land: Array[PackedVector2Array] = []
	var holes: Array[PackedVector2Array] = []
	var coasts: Array[PackedVector2Array] = []
	for index in range(loops.size()):
		var loop: PackedVector2Array = loops[index]
		if loop.size() < 3:
			continue
		if _signed_area(loop) > 0.0:
			land.append(loop)
		else:
			holes.append(loop)
		coasts.append_array(_coast_runs(loop, loop_coast[index]))
	return {"land": land, "holes": holes, "coasts": coasts}


## Consecutive coast points of a loop as open polylines (or one closed loop).
static func _coast_runs(loop: PackedVector2Array, flags: Array[bool]) -> Array[PackedVector2Array]:
	var runs: Array[PackedVector2Array] = []
	var count: int = loop.size()
	var first_gap: int = flags.find(false)
	if first_gap < 0:
		var closed := loop.duplicate()
		closed.append(loop[0])
		runs.append(closed)
		return runs
	var run := PackedVector2Array()
	for step in range(1, count + 1):
		var index: int = (first_gap + step) % count
		if flags[index]:
			run.append(loop[index])
		elif run.size() >= 2:
			runs.append(run)
			run = PackedVector2Array()
		else:
			run.clear()
	if run.size() >= 2:
		runs.append(run)
	return runs


static func _signed_area(loop: PackedVector2Array) -> float:
	var area := 0.0
	for index in range(loop.size()):
		area += loop[index].cross(loop[(index + 1) % loop.size()])
	return area * 0.5
