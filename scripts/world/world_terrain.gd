extends RefCounted
## Terrain for the province world (docs/level_views_plan.md, 7b). One
## TerrainData grows as provinces are generated:
## - elevation is a pure function of position (WorldField), so cells keep
##   their values when the grid is re-allocated to a larger box;
## - lakes are stamped per province, inside it, from a seed per province;
## - drainage is incremental: flow directions, once set, never change. New
##   cells drain (priority flood) into the sea, a lake, an existing settled
##   river, or the frontier (unexplored land). A river that ran off the old
##   frontier simply continues into the new cells, so no cycle can form;
## - rivers inside revealed provinces keep the widths they had when the
##   province was revealed, so bridges and buildings stay valid.

const TerrainData = preload("res://scripts/simulation/terrain_data.gd")
const TerrainGenerator = preload("res://scripts/simulation/terrain_generator.gd")
const Provinces = preload("res://scripts/world/province_grid.gd")
const CoastTracer = preload("res://scripts/world/coast_tracer.gd")
const LandQuery = preload("res://scripts/simulation/land_query.gd")
const ShoreQuery = preload("res://scripts/simulation/shore_query.gd")
const GRID := TerrainData.GRID_KM
const RIVER_CATCHMENT_CELLS := 32.0
## Drainage roots.
const UNSET := 0
const SEA := 1
const LAKE := 2
const FRONTIER := 3
const SINK := 4
const FLOWING := 5
const NEIGHBOURS_8: Array[Vector2i] = [Vector2i(-1, 0), Vector2i(1, 0), Vector2i(0, -1), Vector2i(0, 1), Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(1, 1)]


static func create(field):
	var terrain = TerrainData.new()
	terrain.seed_value = field.seed_value
	terrain.geography_kind = "Province world"
	var seed_value: int = field.seed_value
	terrain.detail_noise = TerrainGenerator._noise(seed_value + 541, 0.00075, 2)
	terrain.visual_relief_noise = TerrainGenerator._noise(seed_value + 613, 0.00045, 3)
	terrain.visual_detail_noise = TerrainGenerator._noise(seed_value + 719, 0.0010, 3)
	terrain.visual_gully_noise = TerrainGenerator._noise(seed_value + 761, 0.00085, 3)
	terrain.climate_noise = TerrainGenerator._noise(seed_value + 823, 0.000035, 2)
	terrain.vegetation_noise = TerrainGenerator._noise(seed_value + 947, 0.000075, 2)
	terrain.ground_noise = TerrainGenerator._noise(seed_value + 991, 0.00055, 3)
	terrain.world = {
		"generated": {},       # Vector2i province -> true
		"revealed": {},        # Vector2i province -> true (rivers frozen)
		"province_lakes": {},  # Vector2i province -> Array[Dictionary]
		"origin": Vector2i.ZERO, # global grid index of cell (0, 0)
		"known": PackedByteArray(),
		"kind": PackedByteArray(),   # UNSET or a root kind, FLOWING otherwise
		"parent": PackedInt32Array(),
		"flow_height": PackedFloat32Array(),
		"accumulation": PackedFloat32Array(),
		"frozen": PackedFloat32Array(),
		"flow_order": PackedInt32Array(),
		"lagoons": [],
	}
	return terrain


## Adds provinces (generated, and optionally revealed) and rebuilds what
## depends on them. Returns timings in microseconds per stage.
static func grow(terrain, field, add_generated: Array[Vector2i], add_revealed: Array[Vector2i] = []) -> Dictionary:
	var stages: Dictionary = {}
	var started: int = Time.get_ticks_usec()
	var world: Dictionary = terrain.world
	var new_provinces: Array[Vector2i] = []
	for grid in add_generated:
		if not world.generated.has(grid):
			world.generated[grid] = true
			new_provinces.append(grid)
	var generated: Array[Vector2i] = []
	for grid in world.generated:
		generated.append(grid)
	_reallocate(terrain, field, generated)
	stages["grid"] = Time.get_ticks_usec() - started
	started = Time.get_ticks_usec()
	_mark_known(terrain, field, new_provinces)
	_fill_elevations(terrain, field)
	stages["elevation"] = Time.get_ticks_usec() - started
	started = Time.get_ticks_usec()
	_trace_land(terrain, field, generated)
	stages["coast"] = Time.get_ticks_usec() - started
	started = Time.get_ticks_usec()
	for grid in new_provinces:
		_stamp_lakes(terrain, field, grid)
	_collect_lakes(terrain)
	stages["lakes"] = Time.get_ticks_usec() - started
	started = Time.get_ticks_usec()
	_drain(terrain, field)
	stages["drainage"] = Time.get_ticks_usec() - started
	started = Time.get_ticks_usec()
	for grid in add_revealed:
		world.revealed[grid] = true
	_accumulate(terrain)
	_record_valleys(terrain)
	_trace_rivers(terrain)
	terrain.index_rivers()
	stages["rivers"] = Time.get_ticks_usec() - started
	started = Time.get_ticks_usec()
	terrain.water_exclusions = load("res://scripts/simulation/water_exclusions.gd").new(terrain)
	stages["water"] = Time.get_ticks_usec() - started
	return stages


## An independent copy to grow on a worker: the live terrain stays untouched
## for the renderers (and for undo) until the grown world is published. Noise
## and the field are pure and shared.
static func copy(source):
	var terrain = TerrainData.new()
	for property in ["seed_value", "bounds", "width", "height", "geography_kind", "detail_noise", "visual_relief_noise", "visual_detail_noise", "visual_gully_noise", "climate_noise", "vegetation_noise", "ground_noise", "land_query", "shore_query", "water_exclusions"]:
		terrain.set(property, source.get(property))
	terrain.elevations = source.elevations.duplicate()
	terrain.visual_valley_depths = source.visual_valley_depths.duplicate()
	terrain.coastline = source.coastline.duplicate()
	terrain.land_polygon = source.land_polygon.duplicate()
	for coast in source.shorelines:
		terrain.shorelines.append(coast.duplicate())
	terrain.lakes.assign(source.lakes.duplicate(true))
	terrain.lake_cells = source.lake_cells.duplicate(true)
	terrain.rivers.assign(source.rivers.duplicate(true))
	terrain.river_cells = source.river_cells.duplicate(true)
	terrain.river_segment_cells = source.river_segment_cells.duplicate(true)
	terrain.world = {}
	for key in source.world:
		var value = source.world[key]
		if value is Dictionary or value is Array:
			value = value.duplicate(true)
		elif value is PackedByteArray or value is PackedInt32Array or value is PackedFloat32Array:
			value = value.duplicate()
		terrain.world[key] = value
	return terrain


## Freezes river widths in newly revealed provinces and rebuilds rivers.
static func reveal(terrain, provinces: Array[Vector2i]) -> void:
	for grid in provinces:
		terrain.world.revealed[grid] = true
	_accumulate(terrain)
	_record_valleys(terrain)
	_trace_rivers(terrain)
	terrain.index_rivers()
	terrain.water_exclusions = load("res://scripts/simulation/water_exclusions.gd").new(terrain)


# --- Grid ---------------------------------------------------------------------

static func _reallocate(terrain, field, generated: Array[Vector2i]) -> void:
	var world: Dictionary = terrain.world
	var box := Rect2()
	for index in range(generated.size()):
		var province_box: Rect2 = Provinces.bounds(field.seed_value, generated[index])
		box = province_box if index == 0 else box.merge(province_box)
	var low := Vector2i(floori(box.position.x / GRID) - 2, floori(box.position.y / GRID) - 2)
	var high := Vector2i(ceili(box.end.x / GRID) + 2, ceili(box.end.y / GRID) + 2)
	var old_origin: Vector2i = world.origin
	var old_width: int = terrain.width
	var old_height: int = terrain.height
	if old_width > 0:
		low = low.min(old_origin)
		high = high.max(old_origin + Vector2i(old_width - 1, old_height - 1))
	var width: int = high.x - low.x + 1
	var height: int = high.y - low.y + 1
	if width == old_width and height == old_height and low == old_origin:
		return
	var count: int = width * height
	var remap := PackedInt32Array()
	remap.resize(old_width * old_height)
	for old_id in range(old_width * old_height):
		var global := old_origin + Vector2i(old_id % old_width, old_id / old_width)
		remap[old_id] = (global.y - low.y) * width + global.x - low.x
	var elevations := PackedFloat32Array()
	elevations.resize(count)
	var valleys := PackedFloat32Array()
	valleys.resize(count)
	var known := PackedByteArray()
	known.resize(count)
	var kind := PackedByteArray()
	kind.resize(count)
	var parent := PackedInt32Array()
	parent.resize(count)
	parent.fill(-1)
	var flow_height := PackedFloat32Array()
	flow_height.resize(count)
	var accumulation := PackedFloat32Array()
	accumulation.resize(count)
	var frozen := PackedFloat32Array()
	frozen.resize(count)
	frozen.fill(-1.0)
	for old_id in range(old_width * old_height):
		var id: int = remap[old_id]
		elevations[id] = terrain.elevations[old_id]
		valleys[id] = terrain.visual_valley_depths[old_id] if old_id < terrain.visual_valley_depths.size() else 0.0
		known[id] = world.known[old_id]
		kind[id] = world.kind[old_id]
		parent[id] = remap[world.parent[old_id]] if world.parent[old_id] >= 0 else -1
		flow_height[id] = world.flow_height[old_id]
		accumulation[id] = world.accumulation[old_id]
		frozen[id] = world.frozen[old_id]
	terrain.elevations = elevations
	terrain.visual_valley_depths = valleys
	world.known = known
	world.kind = kind
	world.parent = parent
	world.flow_height = flow_height
	world.accumulation = accumulation
	world.frozen = frozen
	world.origin = low
	terrain.width = width
	terrain.height = height
	terrain.bounds = Rect2(Vector2(low) * GRID, Vector2(width - 1, height - 1) * GRID)


static func _point(terrain, id: int) -> Vector2:
	return terrain.bounds.position + Vector2(id % terrain.width, id / terrain.width) * GRID


static func _mark_known(terrain, field, provinces: Array[Vector2i]) -> void:
	var mask: PackedByteArray = province_mask(terrain, provinces)
	for id in range(mask.size()):
		if mask[id] == 1:
			terrain.world.known[id] = 1


## Cells whose centre lies in one of the provinces.
static func province_mask(terrain, provinces: Array[Vector2i]) -> PackedByteArray:
	var mask := PackedByteArray()
	mask.resize(terrain.width * terrain.height)
	for grid in provinces:
		var cell: PackedVector2Array = Provinces.polygon(terrain.seed_value, grid)
		var box: Rect2 = Provinces.bounds(terrain.seed_value, grid)
		var x0: int = maxi(0, floori((box.position.x - terrain.bounds.position.x) / GRID))
		var y0: int = maxi(0, floori((box.position.y - terrain.bounds.position.y) / GRID))
		var x1: int = mini(terrain.width - 1, ceili((box.end.x - terrain.bounds.position.x) / GRID))
		var y1: int = mini(terrain.height - 1, ceili((box.end.y - terrain.bounds.position.y) / GRID))
		for y in range(y0, y1 + 1):
			for x in range(x0, x1 + 1):
				var id: int = y * terrain.width + x
				if mask[id] == 0 and Geometry2D.is_point_in_polygon(_point(terrain, id), cell):
					mask[id] = 1
	return mask


## Smoothed elevation for every cell that has none yet: known cells and their
## neighbours (the map and renderers sample one cell beyond the land). The
## smoothing kernel reads raw (pure) neighbours, so a cell's value never
## depends on when it was computed.
static func _fill_elevations(terrain, field) -> void:
	var world: Dictionary = terrain.world
	var wanted := PackedByteArray()
	wanted.resize(terrain.width * terrain.height)
	for id in range(wanted.size()):
		if world.known[id] == 0 or terrain.elevations[id] != 0.0:
			continue
		var x: int = id % terrain.width
		var y: int = id / terrain.width
		for dy in range(-1, 2):
			for dx in range(-1, 2):
				var nx: int = x + dx
				var ny: int = y + dy
				if nx >= 0 and ny >= 0 and nx < terrain.width and ny < terrain.height and terrain.elevations[ny * terrain.width + nx] == 0.0:
					wanted[ny * terrain.width + nx] = 1
	var raw: Dictionary = {}
	var ids: Array[int] = []
	for id in range(wanted.size()):
		if wanted[id] == 1:
			ids.append(id)
	var values := PackedFloat32Array()
	values.resize(ids.size())
	var work := func(index: int):
		values[index] = _smoothed(terrain, field, ids[index])
	var task := WorkerThreadPool.add_group_task(work, ids.size(), maxi(1, mini(8, OS.get_processor_count() - 1)), false, "Province elevation")
	WorkerThreadPool.wait_for_group_task_completion(task)
	for index in range(ids.size()):
		terrain.elevations[ids[index]] = maxf(values[index], 0.5)


static func _smoothed(terrain, field, id: int) -> float:
	var center: Vector2 = _point(terrain, id)
	var total := 0.0
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var weight: float = [1.0, 2.0, 1.0][dx + 1] * [1.0, 2.0, 1.0][dy + 1]
			total += field.raw_elevation(center + Vector2(dx, dy) * GRID) * weight
	return total / 16.0


# --- Land and coast -----------------------------------------------------------

static func _trace_land(terrain, field, generated: Array[Vector2i]) -> void:
	var traced: Dictionary = CoastTracer.trace(field, generated)
	var start: Vector2 = field.start_km
	var mainland := PackedVector2Array()
	for loop in traced.land:
		if Geometry2D.is_point_in_polygon(start, loop):
			mainland = loop
			break
	if mainland.is_empty() and not traced.land.is_empty():
		mainland = traced.land[0]
	terrain.land_polygon = mainland
	terrain.land_query = LandQuery.new(mainland)
	terrain.shorelines.clear()
	var longest := PackedVector2Array()
	for coast in traced.coasts:
		if terrain.land_query.contains(coast[coast.size() / 2]) or _near_polygon(coast[coast.size() / 2], mainland):
			terrain.shorelines.append(coast)
			if coast.size() > longest.size():
				longest = coast
	terrain.coastline = longest
	terrain.shore_query = ShoreQuery.new(terrain.shorelines)
	# Sea enclosed by the mainland becomes a lagoon at sea level.
	terrain.world["lagoons"] = []
	for hole in traced.holes:
		if Geometry2D.is_point_in_polygon(hole[0], mainland) or _near_polygon(hole[0], mainland):
			var center := Vector2.ZERO
			for point in hole:
				center += point
			center /= float(hole.size())
			terrain.world.lagoons.append({"center": center, "radius": TerrainGenerator._lake_bounds_radius(center, hole), "polygon": hole, "level_m": 1.0, "lagoon": true})


static func _near_polygon(point: Vector2, polygon: PackedVector2Array) -> bool:
	for index in range(polygon.size()):
		if point.distance_squared_to(polygon[index]) < 0.0001:
			return true
	return false


# --- Lakes --------------------------------------------------------------------

## Up to two lakes per province, wholly inside it (with a margin), so carving
## their basins only touches the province's own cells.
static func _stamp_lakes(terrain, field, grid: Vector2i) -> void:
	var world: Dictionary = terrain.world
	var lakes: Array[Dictionary] = []
	var cell: PackedVector2Array = Provinces.polygon(field.seed_value, grid)
	var inner: Array = Geometry2D.offset_polygon(cell, -6.0)
	if inner.is_empty():
		world.province_lakes[grid] = lakes
		return
	var area: PackedVector2Array = inner[0]
	var box: Rect2 = Provinces.bounds(field.seed_value, grid)
	var rng := RandomNumberGenerator.new()
	rng.seed = hash([field.seed_value, grid.x, grid.y, 4421])
	var wanted: int = [0, 0, 1, 1, 2][rng.randi_range(0, 4)]
	var attempts := 0
	while lakes.size() < wanted and attempts < 40:
		attempts += 1
		var center: Vector2 = box.position + Vector2(rng.randf(), rng.randf()) * box.size
		var major: bool = rng.randf() < 0.2
		var axes := Vector2(rng.randf_range(8.0, 14.0), rng.randf_range(2.0, 4.0)) if major else Vector2(rng.randf_range(3.0, 7.0), rng.randf_range(1.0, 2.6))
		if not Geometry2D.is_point_in_polygon(center, area) or not terrain.land_query.contains(center):
			continue
		if terrain.elevation_at(center) > (340.0 if major else 500.0) or terrain.slope_at(center) > 0.075:
			continue
		var shore: PackedVector2Array = TerrainGenerator._lake_polygon(center, axes, rng.randf_range(-PI, PI), field.seed_value + attempts * 101 + grid.x * 7 + grid.y * 13)
		var radius: Vector2 = TerrainGenerator._lake_bounds_radius(center, shore)
		var valid := true
		for point in shore:
			if not Geometry2D.is_point_in_polygon(point, area) or not terrain.land_query.contains(point) or field.coast_distance(point) < 3.0:
				valid = false
				break
		for lake in lakes:
			valid = valid and center.distance_to(lake.center) > radius.length() + lake.radius.length() + 3.0
		if not valid:
			continue
		var shore_level := INF
		for point in shore:
			var outward: Vector2 = (point - center).normalized()
			for distance_km in [0.0, 2.0, 4.0]:
				shore_level = minf(shore_level, terrain.elevation_at(point + outward * distance_km))
		var lake := {"center": center, "radius": radius, "polygon": shore, "level_m": maxf(1.0, shore_level - 2.0), "province": grid}
		lakes.append(lake)
		_carve(terrain, lake)
	world.province_lakes[grid] = lakes


static func _carve(terrain, lake: Dictionary) -> void:
	var center: Vector2 = lake.center
	var radius: Vector2 = lake.radius
	var from_x: int = maxi(0, floori((center.x - radius.x * 1.25 - terrain.bounds.position.x) / GRID))
	var to_x: int = mini(terrain.width - 1, ceili((center.x + radius.x * 1.25 - terrain.bounds.position.x) / GRID))
	var from_y: int = maxi(0, floori((center.y - radius.y * 1.25 - terrain.bounds.position.y) / GRID))
	var to_y: int = mini(terrain.height - 1, ceili((center.y + radius.y * 1.25 - terrain.bounds.position.y) / GRID))
	for y in range(from_y, to_y + 1):
		for x in range(from_x, to_x + 1):
			var id: int = y * terrain.width + x
			var point: Vector2 = _point(terrain, id)
			if Geometry2D.is_point_in_polygon(point, lake.polygon):
				var falloff: float = pow((point.x - center.x) / radius.x, 2.0) + pow((point.y - center.y) / radius.y, 2.0)
				terrain.elevations[id] = maxf(1.0, minf(terrain.elevations[id], float(lake.level_m) - 8.0 - 18.0 * maxf(0.0, 1.0 - falloff)))


static func _collect_lakes(terrain) -> void:
	terrain.lakes.clear()
	var provinces: Array = terrain.world.province_lakes.keys()
	provinces.sort_custom(func(a: Vector2i, b: Vector2i) -> bool: return a.y < b.y or (a.y == b.y and a.x < b.x))
	for grid in provinces:
		terrain.lakes.append_array(terrain.world.province_lakes[grid])
	terrain.lakes.append_array(terrain.world.lagoons)
	terrain.index_lakes()


# --- Drainage -----------------------------------------------------------------

## A land cell: known, inside the traced mainland, and not under a lake.
static func _land(terrain, id: int) -> bool:
	return terrain.world.known[id] == 1 and terrain.land_query.contains(_point(terrain, id))


static func _at_frontier(terrain, id: int) -> bool:
	var x: int = id % terrain.width
	var y: int = id / terrain.width
	for step in NEIGHBOURS_8:
		var nx: int = x + step.x
		var ny: int = y + step.y
		if nx < 0 or ny < 0 or nx >= terrain.width or ny >= terrain.height or terrain.world.known[ny * terrain.width + nx] == 0:
			return true
	return false


static func _drain(terrain, field) -> void:
	var world: Dictionary = terrain.world
	var count: int = terrain.width * terrain.height
	var land := PackedByteArray()
	land.resize(count)
	for id in range(count):
		if world.known[id] == 1 and _land(terrain, id):
			land[id] = 1
	# Cells to (re)process: new land, and old frontier roots no longer at the
	# frontier (rivers that ran off the map continue from them).
	var todo := PackedByteArray()
	todo.resize(count)
	for id in range(count):
		if land[id] == 0:
			continue
		if world.kind[id] == UNSET or (world.kind[id] == FRONTIER and not _at_frontier(terrain, id)):
			todo[id] = 1
			world.kind[id] = UNSET
			world.parent[id] = -1
	var roots: PackedByteArray = _roots(terrain, land)
	var heap: Array[int] = []
	var visited := PackedByteArray()
	visited.resize(count)
	for id in range(count):
		if todo[id] == 1:
			var point: Vector2 = _point(terrain, id)
			var lake: Dictionary = TerrainGenerator._lake_at(terrain, point)
			if not lake.is_empty():
				world.kind[id] = LAKE
				world.flow_height[id] = float(lake.level_m)
			elif field.coast_distance(point) <= GRID * 1.2:
				world.kind[id] = SEA
				world.flow_height[id] = 1.0
			elif _at_frontier(terrain, id):
				world.kind[id] = FRONTIER
				world.flow_height[id] = terrain.elevations[id]
			else:
				world.flow_height[id] = terrain.elevations[id]
				continue
			visited[id] = 1
			TerrainGenerator._priority_push(heap, world.flow_height, id)
		elif land[id] == 1 and roots[id] in [SEA, LAKE, SINK] and _next_to(terrain, todo, id):
			# A settled river: new cells may join it.
			visited[id] = 1
			TerrainGenerator._priority_push(heap, world.flow_height, id)
	while not heap.is_empty():
		var id: int = TerrainGenerator._priority_pop(heap, world.flow_height)
		var x: int = id % terrain.width
		var y: int = id / terrain.width
		for step in NEIGHBOURS_8:
			var nx: int = x + step.x
			var ny: int = y + step.y
			if nx < 0 or ny < 0 or nx >= terrain.width or ny >= terrain.height:
				continue
			var other: int = ny * terrain.width + nx
			if todo[other] == 0 or visited[other] == 1:
				continue
			visited[other] = 1
			world.parent[other] = id
			world.kind[other] = FLOWING
			TerrainGenerator._priority_push(heap, world.flow_height, other)
	# Cells the flood could not reach (walled in by rivers still running to
	# the frontier) end in a small sink.
	for id in range(count):
		if todo[id] == 1 and visited[id] == 0:
			world.kind[id] = SINK


static func _next_to(terrain, mask: PackedByteArray, id: int) -> bool:
	var x: int = id % terrain.width
	var y: int = id / terrain.width
	for step in NEIGHBOURS_8:
		var nx: int = x + step.x
		var ny: int = y + step.y
		if nx >= 0 and ny >= 0 and nx < terrain.width and ny < terrain.height and mask[ny * terrain.width + nx] == 1:
			return true
	return false


## The root kind each land cell drains to (UNSET for cells not yet drained).
static func _roots(terrain, land: PackedByteArray) -> PackedByteArray:
	var world: Dictionary = terrain.world
	var count: int = terrain.width * terrain.height
	var roots := PackedByteArray()
	roots.resize(count)
	for id in range(count):
		if land[id] == 0 or roots[id] != 0:
			continue
		var path: Array[int] = []
		var cursor: int = id
		var found: int = UNSET
		while cursor >= 0:
			if roots[cursor] != 0:
				found = roots[cursor]
				break
			path.append(cursor)
			if world.parent[cursor] < 0:
				found = world.kind[cursor] if world.kind[cursor] != FLOWING else UNSET
				break
			cursor = world.parent[cursor]
			if path.size() > count:
				break
		for step in path:
			roots[step] = found
	return roots


static func root_kinds(terrain) -> PackedByteArray:
	var land := PackedByteArray()
	land.resize(terrain.width * terrain.height)
	for id in range(land.size()):
		if terrain.world.kind[id] != UNSET:
			land[id] = 1
	return _roots(terrain, land)


# --- Rivers -------------------------------------------------------------------

static func _accumulate(terrain) -> void:
	var world: Dictionary = terrain.world
	var count: int = terrain.width * terrain.height
	var children := PackedInt32Array()
	children.resize(count)
	for id in range(count):
		if world.kind[id] != UNSET and world.parent[id] >= 0:
			children[world.parent[id]] += 1
	var accumulation := PackedFloat32Array()
	accumulation.resize(count)
	var queue := PackedInt32Array()
	for id in range(count):
		if world.kind[id] != UNSET:
			accumulation[id] = 1.0
			if children[id] == 0:
				queue.append(id)
	var index := 0
	while index < queue.size():
		var id: int = queue[index]
		index += 1
		var downstream: int = world.parent[id]
		if downstream < 0:
			continue
		accumulation[downstream] += accumulation[id]
		children[downstream] -= 1
		if children[downstream] == 0:
			queue.append(downstream)
	world.flow_order = queue
	# Revealed provinces keep the catchment they had when revealed.
	var revealed: Array[Vector2i] = []
	for grid in world.revealed:
		revealed.append(grid)
	var in_revealed: PackedByteArray = province_mask(terrain, revealed)
	for id in range(count):
		if world.kind[id] != UNSET and world.frozen[id] < 0.0 and in_revealed[id] == 1:
			world.frozen[id] = accumulation[id]
	for id in range(count):
		if world.frozen[id] >= 0.0:
			accumulation[id] = world.frozen[id]
	world.accumulation = accumulation


static func _record_valleys(terrain) -> void:
	var world: Dictionary = terrain.world
	var count: int = terrain.width * terrain.height
	terrain.visual_valley_depths.resize(count)
	terrain.visual_valley_depths.fill(0.0)
	for id in range(count):
		if world.kind[id] == UNSET or world.parent[id] < 0 or world.accumulation[id] < 12.0:
			continue
		var depth: float = minf(34.0, (sqrt(world.accumulation[id]) - 3.0) * 3.0)
		var x: int = id % terrain.width
		var y: int = id / terrain.width
		for offset_y in range(-2, 3):
			for offset_x in range(-2, 3):
				var nx: int = x + offset_x
				var ny: int = y + offset_y
				if nx < 0 or ny < 0 or nx >= terrain.width or ny >= terrain.height:
					continue
				var other: int = ny * terrain.width + nx
				if world.kind[other] != UNSET:
					terrain.visual_valley_depths[other] = maxf(terrain.visual_valley_depths[other], depth * exp(-0.55 * float(offset_x * offset_x + offset_y * offset_y)))


## Rivers as streams: from each mouth upstream, the tributary with the larger
## catchment continues the stream and the others start their own. Streams are
## traced from their top cell down to their mouth or confluence.
static func _trace_rivers(terrain) -> void:
	var world: Dictionary = terrain.world
	var count: int = terrain.width * terrain.height
	var river := PackedByteArray()
	river.resize(count)
	for id in range(count):
		if world.kind[id] == FLOWING and world.accumulation[id] >= RIVER_CATCHMENT_CELLS and TerrainGenerator._lake_at(terrain, _point(terrain, id)).is_empty():
			river[id] = 1
	var levels: PackedFloat32Array = world.flow_height.duplicate()
	for id in range(count):
		if world.kind[id] == FLOWING:
			levels[id] = terrain.elevations[id]
	for id in world.flow_order:
		var downstream: int = world.parent[id]
		if river[id] == 1 and downstream >= 0:
			levels[downstream] = minf(levels[downstream], levels[id] - 0.01)
	# The trunk child of each river cell: largest catchment, then lowest id.
	var trunk := PackedInt32Array()
	trunk.resize(count)
	trunk.fill(-1)
	for id in range(count):
		if river[id] == 0:
			continue
		var downstream: int = world.parent[id]
		if downstream < 0:
			continue
		var current: int = trunk[downstream]
		if current < 0 or world.accumulation[id] > world.accumulation[current] or (world.accumulation[id] == world.accumulation[current] and id < current):
			trunk[downstream] = id
	terrain.rivers.clear()
	for id in range(count):
		if river[id] == 0 or trunk[id] >= 0:
			continue
		# `id` is the top of a stream: walk down while this stream is the trunk.
		var line := PackedVector2Array()
		var line_levels := PackedFloat32Array()
		var widths := PackedFloat32Array()
		var cursor: int = id
		var largest := 0.0
		var outlet := "frontier"
		while true:
			var point: Vector2 = _point(terrain, cursor)
			line.append(point)
			line_levels.append(levels[cursor])
			widths.append(TerrainGenerator._river_width(world.accumulation[cursor]))
			largest = maxf(largest, world.accumulation[cursor])
			var downstream: int = world.parent[cursor]
			if downstream < 0:
				outlet = "frontier"
				break
			var downstream_point: Vector2 = _point(terrain, downstream)
			var lake_entry: Dictionary = TerrainGenerator._first_lake_crossing(terrain, point, downstream_point)
			if not lake_entry.is_empty():
				line.append(lake_entry.point)
				line_levels.append(float(lake_entry.lake.level_m))
				widths.append(widths[-1])
				outlet = "lake"
				break
			if river[downstream] == 0:
				var root_kind: int = world.kind[downstream]
				if root_kind == SEA:
					line.append(downstream_point)
					line_levels.append(world.flow_height[downstream])
					widths.append(widths[-1])
					line.append(terrain.closest_shore(downstream_point))
					line_levels.append(0.0)
					widths.append(widths[-1])
					outlet = "sea"
				elif root_kind == FRONTIER:
					line.append(downstream_point)
					line_levels.append(levels[downstream])
					widths.append(widths[-1])
					outlet = "frontier"
				else:
					outlet = "sink"
				break
			if trunk[downstream] != cursor:
				line.append(downstream_point)
				line_levels.append(levels[downstream])
				widths.append(widths[-1])
				outlet = "confluence"
				break
			cursor = downstream
		if line.size() < 3:
			continue
		if outlet == "lake":
			var lake_level: float = line_levels[-1]
			for index in range(line_levels.size() - 2, -1, -1):
				line_levels[index] = maxf(line_levels[index], lake_level)
		for index in range(1, line_levels.size()):
			line_levels[index] = minf(line_levels[index], line_levels[index - 1])
		var smoothed: Dictionary = TerrainGenerator._smooth_river(line, line_levels, widths, outlet)
		terrain.rivers.append({"points": smoothed.points, "levels": smoothed.levels, "widths_km": smoothed.widths_km, "width_km": TerrainGenerator._river_width(largest), "outlet": outlet})
