extends SceneTree
## Growable terrain and drainage (7b): over several seeds and two growth
## orders, every drained cell reaches the sea, a lake, a sink or a cell still
## at the frontier; rivers run downhill; elevations never change once set;
## rivers inside revealed provinces stay where they were.

const Provinces = preload("res://scripts/world/province_grid.gd")
const WorldField = preload("res://scripts/world/world_field.gd")
const WorldTerrain = preload("res://scripts/world/world_terrain.gd")
const SEEDS := [1729, 42, 3, 77, 31337]

var errors := PackedStringArray()


func _initialize() -> void:
	for seed_value in SEEDS:
		for order in ["ring", "single"]:
			_run(seed_value, order)
	if errors.is_empty():
		print("World drainage passed.")
	else:
		push_error("; ".join(errors.slice(0, 12)))
	quit(0 if errors.is_empty() else 1)


func _run(seed_value: int, order: String) -> void:
	var label := "seed %d %s" % [seed_value, order]
	var field = WorldField.new(seed_value)
	var terrain = WorldTerrain.create(field)
	var started := Time.get_ticks_usec()
	var stages: Dictionary = WorldTerrain.grow(terrain, field, Provinces.ring(Vector2i.ZERO, 1), [Vector2i.ZERO])
	var first_ms: float = (Time.get_ticks_usec() - started) / 1000.0
	_check(terrain, label + " start")
	var revealed_rivers: Dictionary = _river_points(terrain, field, [Vector2i.ZERO])
	var elevations: Dictionary = _elevations(terrain)
	var growth_ms := 0.0
	var steps: Array = []
	var outer: Array[Vector2i] = []
	for grid in Provinces.ring(Vector2i.ZERO, 2):
		if not terrain.world.generated.has(grid):
			outer.append(grid)
	if order == "ring":
		steps.append([outer, []])
	else:
		var rng := RandomNumberGenerator.new()
		rng.seed = seed_value
		for index in range(outer.size() - 1, 0, -1):
			var other: int = rng.randi_range(0, index)
			var swap: Vector2i = outer[index]
			outer[index] = outer[other]
			outer[other] = swap
		for grid in outer:
			steps.append([[grid] as Array[Vector2i], []])
	for step in steps:
		var add: Array[Vector2i] = []
		add.assign(step[0])
		started = Time.get_ticks_usec()
		WorldTerrain.grow(terrain, field, add)
		growth_ms += (Time.get_ticks_usec() - started) / 1000.0
		_check(terrain, label + " grown")
	var after: Dictionary = _river_points(terrain, field, [Vector2i.ZERO])
	var moved := 0
	for key in revealed_rivers:
		if not after.has(key):
			moved += 1
	var added := 0
	for key in after:
		if not revealed_rivers.has(key):
			added += 1
	if moved > 0 or added > 0:
		errors.append("%s: rivers in the revealed province changed (%d of %d points gone, %d new)" % [label, moved, revealed_rivers.size(), added])
	var changed := 0
	var now: Dictionary = _elevations(terrain)
	for key in elevations:
		if now.get(key, -1.0) != elevations[key]:
			changed += 1
	if changed > 0:
		errors.append("%s: %d cell elevations changed when the world grew" % [label, changed])
	var counts: Dictionary = {}
	for river in terrain.rivers:
		counts[river.outlet] = counts.get(river.outlet, 0) + 1
	print("%s: first 7 provinces %.0f ms %s; then %d growth steps %.0f ms; %d rivers %s, %d lakes" % [label, first_ms, stages, steps.size(), growth_ms, terrain.rivers.size(), counts, terrain.lakes.size()])


func _check(terrain, label: String) -> void:
	var world: Dictionary = terrain.world
	var roots: PackedByteArray = WorldTerrain.root_kinds(terrain)
	var unresolved := 0
	var stale_frontier := 0
	var sinks := 0
	for id in range(roots.size()):
		if world.kind[id] == WorldTerrain.UNSET:
			continue
		if roots[id] == WorldTerrain.UNSET:
			unresolved += 1
		if world.parent[id] < 0 and world.kind[id] == WorldTerrain.FRONTIER and not WorldTerrain._at_frontier(terrain, id):
			stale_frontier += 1
		if world.parent[id] < 0 and world.kind[id] == WorldTerrain.SINK:
			sinks += 1
	if unresolved > 0:
		errors.append("%s: %d cells drain nowhere (a cycle or a broken chain)" % [label, unresolved])
	if stale_frontier > 0:
		errors.append("%s: %d rivers end at a frontier that is no longer the frontier" % [label, stale_frontier])
	if sinks > 40:
		errors.append("%s: %d sink cells" % [label, sinks])
	for river in terrain.rivers:
		var levels: PackedFloat32Array = river.levels
		for index in range(1, levels.size()):
			if levels[index] > levels[index - 1] + 0.001:
				errors.append("%s: a river runs uphill" % label)
				return


## River points well inside the given provinces (4 km from their border).
func _river_points(terrain, field, provinces: Array) -> Dictionary:
	var result: Dictionary = {}
	for river in terrain.rivers:
		for point in river.points:
			var inside := true
			for angle in range(8):
				inside = inside and provinces.has(Provinces.at_point(field.seed_value, point + Vector2.from_angle(angle * PI / 4.0) * 4.0))
			if inside:
				result[Vector2i(roundi(point.x * 1000.0), roundi(point.y * 1000.0))] = true
	return result


func _elevations(terrain) -> Dictionary:
	var result: Dictionary = {}
	var origin: Vector2i = terrain.world.origin
	for id in range(terrain.width * terrain.height):
		if terrain.world.known[id] == 1:
			result[origin + Vector2i(id % terrain.width, id / terrain.width)] = terrain.elevations[id]
	return result
