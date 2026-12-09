extends SceneTree
## Phase 7a: a new game joins one town and generates only it and its nearest
## neighbours in detail. Hidden town sites have no people or streets. Joining
## a discovered town (on the worker path) reveals the towns around it,
## generated in full and connected by road, and the next day still runs.

const Setup = preload("res://scripts/simulation/region_setup.gd")
const Unlocks = preload("res://scripts/world/city_unlocks.gd")
const RoadRebuild = preload("res://scripts/simulation/road_rebuild.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")
const LevelStack = preload("res://scripts/levels/level_stack.gd")
const ProvinceWorld = preload("res://scripts/world/province_world.gd")
const Provinces = preload("res://scripts/world/province_grid.gd")

const SEED = 8752568

var errors := PackedStringArray()
var region # LevelStack reads the live world from its host's `region`


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var started: int = Time.get_ticks_msec()
	var built: Dictionary = Setup.build(SEED, 0.1)
	var generation_ms: int = Time.get_ticks_msec() - started
	region = built["region"]
	if not built["errors"].is_empty():
		return _finish(["Generation failed: %s" % built["errors"]])
	print("Generated in %d ms" % generation_ms)
	var joined: Array[int] = Unlocks.joined_ids(region)
	if joined.size() != 1 or joined[0] != region.start_city_id:
		errors.append("Exactly the start town must be joined, got %s" % [joined])
	var start: Dictionary = region.cities[region.start_city_id]
	print("Start: %s (%s, %s), %d residents" % [start.name, start.settlement_role, start.founding_reason, _residents(region, region.start_city_id)])
	var discovered: Array[int] = []
	for city_id in region.inhabited_city_ids:
		var state: String = Unlocks.status(region, city_id)
		if state == Unlocks.DISCOVERED:
			discovered.append(city_id)
		if state == Unlocks.HIDDEN and (_residents(region, city_id) > 0 or _has_streets(region, city_id)):
			errors.append("Hidden town %d has residents or streets" % city_id)
		if state != Unlocks.HIDDEN and (_residents(region, city_id) == 0 or not _has_streets(region, city_id)):
			errors.append("Revealed town %d has no residents or streets" % city_id)
	print("Discovered: %s; hidden inhabited sites: %d" % [discovered.map(func(id): return region.cities[id].name), region.inhabited_city_ids.size() - discovered.size() - 1])
	if discovered.is_empty():
		errors.append("No neighbour was discovered")
	_check_connected(region, "start")
	var levels = LevelStack.new()
	levels.host = self
	levels.reset()
	var home: int = region.city_jurisdiction_ids[region.start_city_id]
	if levels.area_id != home or levels.path() != [home]:
		errors.append("A new game must open in the start town with nothing above it, got path %s" % [levels.path()])
	if levels.can_enter(0) or levels.can_enter(levels.ancestor_of_kind(home, "Region")):
		errors.append("State and Region must stay closed with one joined town")
	if levels.can_enter(region.city_jurisdiction_ids[discovered[0]]):
		errors.append("A discovered town must not open before it joins")
	# Join the nearest discovered town as the player would, on the worker path.
	var target: int = discovered[0]
	region.dev_mode = true
	var requirement: Dictionary = Unlocks.join_requirement(region, target)
	if not requirement.ok:
		errors.append("A dev-mode join must be allowed: %s" % requirement.reason)
	started = Time.get_ticks_msec()
	var join_result: Dictionary = RoadRebuild.edit(region, built["traffic_state"], built["clock"].unix_seconds, built["flow"], {"kind": "join_city", "city_id": target})
	print("Joining %s took %d ms" % [region.cities[target].name, Time.get_ticks_msec() - started])
	if join_result.get("edit_failed", false):
		return _finish(errors + PackedStringArray(["Join failed: %s" % join_result.reason]))
	if not Unlocks.is_joined(join_result.region, target) or Unlocks.awaiting_exploration(join_result.region) != target:
		errors.append("A joined town must be usable at once and wait to be explored around")
	if join_result.region.cities.size() != region.cities.size():
		errors.append("Joining itself must not grow the world (exploring does, in the background)")
	# Then the game explores around it, as main does in the background.
	started = Time.get_ticks_msec()
	var result: Dictionary = RoadRebuild.edit(join_result.region, join_result["traffic_state"], built["clock"].unix_seconds, join_result["flow"], {"kind": "explore", "city_id": target})
	print("Exploring around %s took %d ms" % [region.cities[target].name, Time.get_ticks_msec() - started])
	var timings: Dictionary = result.get("edit_outcome", {}).get("stages_us", {}).duplicate()
	for key in result.get("stages_us", {}):
		if key != "edit":
			timings["after: " + key] = result.stages_us[key]
	var names: Array = timings.keys()
	names.sort_custom(func(a, b): return timings[a] > timings[b])
	for name in names:
		print("  %6d ms  %s" % [timings[name] / 1000, name])
	if result.get("edit_failed", false):
		return _finish(errors + PackedStringArray(["Exploring failed: %s" % result.reason]))
	var after = result["region"]
	if not result["errors"].is_empty():
		errors.append("World invalid after joining: %s" % result["errors"])
	if not Unlocks.is_joined(after, target) or Unlocks.is_joined(region, target) or Unlocks.awaiting_exploration(after) >= 0:
		errors.append("Joining and exploring must publish a new world with the town joined and explored")
	var found: Array = result["edit_outcome"].discovered
	print("Joining revealed: %s" % [found.map(func(id): return after.cities[id].name)])
	if found.is_empty():
		errors.append("Joining revealed no towns")
	for city_id in found:
		if Unlocks.status(after, city_id) != Unlocks.DISCOVERED or _residents(after, city_id) == 0 or not _has_streets(after, city_id):
			errors.append("Revealed town %d was not generated in full" % city_id)
		var buildings := 0
		for neighborhood_id in after.cities[city_id]["neighborhood_ids"]:
			buildings += after.neighborhoods[neighborhood_id].buildings.size()
		if buildings == 0:
			errors.append("Revealed town %d has no buildings" % city_id)
	_check_connected(after, "join")
	_check_growth(region, after, result["edit_outcome"])
	var day: Dictionary = DayCalculator.advance_day(after, after.current_day_key + 1, result["flow"], result["traffic_state"])
	if day.is_empty():
		errors.append("The next day did not run after joining")
	_finish(errors)


## Phase 7b step 4: joining generates the ring of provinces around the newly
## revealed towns on a copy of the terrain; the live world is untouched (the
## renderers and the undo entry keep it), and terrain already generated keeps
## its heights and its revealed rivers.
func _check_growth(before, after, outcome: Dictionary) -> void:
	var before_provinces: int = before.provinces.size()
	print("Provinces: %d before, %d after (%d added)" % [before_provinces, after.provinces.size(), int(outcome.get("provinces_added", 0))])
	if after.terrain == before.terrain:
		errors.append("Joining must grow a copy of the terrain, not the live one")
	if before.terrain.world.generated.size() != before_provinces:
		errors.append("The live terrain grew during the join")
	for grid in ProvinceWorld.revealed_provinces(after):
		for neighbour in Provinces.ring(grid, 1):
			if not after.provinces.has(neighbour):
				errors.append("Province %s next to a revealed town was not generated" % [neighbour])
	if after.cities.size() > before.cities.size() and after.provinces.size() == before_provinces:
		errors.append("Towns were added without provinces")
	var changed := 0
	var samples := 0
	for city_id in before.starting_city_ids:
		var center: Vector2 = before.cities[city_id].center_km
		for index in range(24):
			var point: Vector2 = center + Vector2.from_angle(index * 0.9) * (0.5 + index * 0.4)
			samples += 1
			if not is_equal_approx(before.terrain.elevation_at(point), after.terrain.elevation_at(point)) or before.terrain.water_at(point) != after.terrain.water_at(point):
				changed += 1
	if changed > 0:
		errors.append("%d of %d terrain samples near revealed towns changed when the world grew" % [changed, samples])
	if after.jurisdictions[0].polygon_km == before.jurisdictions[0].polygon_km and after.provinces.size() > before_provinces:
		errors.append("The state's land did not grow with the world")
	for city_id in range(before.cities.size(), after.cities.size()):
		if Unlocks.status(after, city_id) != Unlocks.HIDDEN or _residents(after, city_id) > 0:
			errors.append("New town site %d must start hidden and empty" % city_id)


func _check_connected(region, label: String) -> void:
	# Towns start apart until country roads come back.
	if not load("res://scripts/simulation/road_network_generator.gd").COUNTRY_ROADS:
		return
	var start_hub: int = region.city_hub_node_ids[region.start_city_id]
	var roots: Array[int] = [start_hub]
	var from_start: PackedByteArray = RoadGraph._nodes_connected_to(region, roots)
	for city_id in region.starting_city_ids:
		if from_start[region.city_hub_node_ids[city_id]] == 0:
			errors.append("%s: town %s is not reachable by road from the start" % [label, region.cities[city_id].name])


static func _residents(region, city_id: int) -> int:
	var total := 0
	for neighborhood_id in region.cities[city_id]["neighborhood_ids"]:
		total += int(region.neighborhoods[neighborhood_id].population)
	return total


static func _has_streets(region, city_id: int) -> bool:
	for neighborhood_id in region.cities[city_id]["neighborhood_ids"]:
		if region.neighborhoods[neighborhood_id].street_layout != null:
			return true
	return false


func _finish(found) -> void:
	if not found.is_empty():
		push_error("; ".join(found))
	quit(1 if not found.is_empty() else 0)
