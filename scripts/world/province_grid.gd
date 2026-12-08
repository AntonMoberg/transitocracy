extends RefCounted
## Provinces: the unit of world generation (docs/level_views_plan.md §8.1, 7b).
## A jittered triangular lattice of ~40 km cells; each cell's polygon is its
## Voronoi cell among nearby sites. Everything here is a pure function of the
## seed and the grid coordinate, so provinces can be built in any order.

const SPACING_KM := 40.0
const ROW_HEIGHT := 0.8660254
const JITTER := 0.55
## Province (0, 0) sits here, so coordinates stay positive as the world grows
## a few hundred kilometres in every direction.
const ORIGIN_KM := Vector2(1200.0, 1200.0)
## The six lattice neighbours of a cell.
const NEIGHBOURS: Array[Vector2i] = [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1), Vector2i(1, -1), Vector2i(-1, 1)]


static func site(seed_value: int, grid: Vector2i) -> Vector2:
	var base := Vector2(float(grid.x) + float(grid.y) * 0.5, float(grid.y) * ROW_HEIGHT) * SPACING_KM
	var jitter := Vector2(random(seed_value, grid, 0) - 0.5, random(seed_value, grid, 1) - 0.5) * SPACING_KM * JITTER
	return ORIGIN_KM + base + jitter


static func at_point(seed_value: int, point: Vector2) -> Vector2i:
	var local: Vector2 = point - ORIGIN_KM
	var row: float = local.y / (SPACING_KM * ROW_HEIGHT)
	var approximate := Vector2i(roundi(local.x / SPACING_KM - row * 0.5), roundi(row))
	var best: Vector2i = approximate
	var best_distance := INF
	for offset_y in range(-2, 3):
		for offset_x in range(-2, 3):
			var grid := approximate + Vector2i(offset_x, offset_y)
			var distance: float = point.distance_squared_to(site(seed_value, grid))
			if distance < best_distance:
				best_distance = distance
				best = grid
	return best


## The province's Voronoi cell. Neighbouring cells share their borders exactly.
static func polygon(seed_value: int, grid: Vector2i) -> PackedVector2Array:
	var center: Vector2 = site(seed_value, grid)
	var reach: float = SPACING_KM * 1.6
	var cell := PackedVector2Array([center + Vector2(-reach, -reach), center + Vector2(reach, -reach), center + Vector2(reach, reach), center + Vector2(-reach, reach)])
	for offset_y in range(-2, 3):
		for offset_x in range(-2, 3):
			if offset_x == 0 and offset_y == 0:
				continue
			cell = _clip_to_bisector(cell, center, site(seed_value, grid + Vector2i(offset_x, offset_y)))
	return cell


static func bounds(seed_value: int, grid: Vector2i) -> Rect2:
	var cell: PackedVector2Array = polygon(seed_value, grid)
	var box := Rect2(cell[0], Vector2.ZERO)
	for point in cell:
		box = box.expand(point)
	return box


## Grid cells within `rings` lattice steps of `grid`, nearest first.
static func ring(grid: Vector2i, rings: int) -> Array[Vector2i]:
	var result: Array[Vector2i] = [grid]
	var seen := {grid: true}
	var frontier: Array[Vector2i] = [grid]
	for step in range(rings):
		var next: Array[Vector2i] = []
		for cell in frontier:
			for offset in NEIGHBOURS:
				var neighbour: Vector2i = cell + offset
				if not seen.has(neighbour):
					seen[neighbour] = true
					next.append(neighbour)
					result.append(neighbour)
		frontier = next
	return result


static func random(seed_value: int, grid: Vector2i, salt: int) -> float:
	var value: int = posmod(seed_value * 1000003 + grid.x * 73856093 + grid.y * 19349663 + salt * 83492791 + 5003, 2147483647)
	value = (((value >> 16) ^ value) * 0x45d9f3b) & 0x7fffffff
	value = (((value >> 16) ^ value) * 0x45d9f3b) & 0x7fffffff
	value = (value >> 16) ^ value
	return float(value) / 2147483647.0


static func _clip_to_bisector(cell: PackedVector2Array, center: Vector2, neighbour: Vector2) -> PackedVector2Array:
	if cell.is_empty():
		return cell
	var midpoint: Vector2 = (center + neighbour) * 0.5
	var normal: Vector2 = neighbour - center
	var clipped := PackedVector2Array()
	var previous: Vector2 = cell[-1]
	var previous_distance: float = (previous - midpoint).dot(normal)
	for current in cell:
		var current_distance: float = (current - midpoint).dot(normal)
		if (previous_distance <= 0.0) != (current_distance <= 0.0):
			clipped.append(previous.lerp(current, previous_distance / (previous_distance - current_distance)))
		if current_distance <= 0.0:
			clipped.append(current)
		previous = current
		previous_distance = current_distance
	return clipped
