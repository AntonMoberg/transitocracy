extends SceneTree
## Phase 7b step 5: a world that grew through play (a town joined, so the
## world depends on play order) saves and loads with its towns, districts,
## buildings, roads, terrain and growth state intact, and the next day runs.

const Setup = preload("res://scripts/simulation/region_setup.gd")
const Unlocks = preload("res://scripts/world/city_unlocks.gd")
const RoadRebuild = preload("res://scripts/simulation/road_rebuild.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")
const SaveGame = preload("res://scripts/game/save_game.gd")

const SEED = 8752568
const PATH := "user://test_saves/save_load_smoke.save"

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var built: Dictionary = Setup.build(SEED, 0.1)
	if not built.errors.is_empty():
		return _finish(["Generation failed: %s" % built.errors])
	var region = built.region
	region.dev_mode = true
	var target := -1
	for city_id in region.inhabited_city_ids:
		if Unlocks.status(region, city_id) == Unlocks.DISCOVERED:
			target = city_id
			break
	var joined: Dictionary = RoadRebuild.edit(region, built.traffic_state, built.clock.unix_seconds, built.flow, {"kind": "join_city", "city_id": target})
	if joined.get("edit_failed", false):
		return _finish(["Join failed: %s" % joined.reason])
	region = joined.region
	# Save between the join and the exploring around it: loading picks it up.
	var waiting: Dictionary = SaveGame.save(region, built.clock.unix_seconds, PATH)
	var resumed: Dictionary = SaveGame.load_game(PATH)
	if not waiting.ok or not resumed.errors.is_empty() or Unlocks.awaiting_exploration(resumed.region) != target:
		errors.append("A save made before exploring must still explore after loading")
	joined = RoadRebuild.edit(region, joined.traffic_state, built.clock.unix_seconds, joined.flow, {"kind": "explore", "city_id": target})
	if joined.get("edit_failed", false):
		return _finish(["Exploring failed: %s" % joined.reason])
	region = joined.region
	var saved: Dictionary = SaveGame.save(region, built.clock.unix_seconds, PATH)
	if not saved.ok:
		return _finish([saved.reason])
	var bytes: int = FileAccess.get_file_as_bytes(PATH).size()
	var started: int = Time.get_ticks_msec()
	var loaded: Dictionary = SaveGame.load_game(PATH)
	print("Saved in %d ms (%d kB); loaded in %d ms" % [saved.ms, bytes / 1024, Time.get_ticks_msec() - started])
	if not loaded.errors.is_empty():
		return _finish(["Loaded world is invalid: %s" % loaded.errors])
	var after = loaded.region
	_same("towns", region.cities.size(), after.cities.size())
	_same("town status", region.city_status, after.city_status)
	_same("provinces", region.provinces.keys(), after.provinces.keys())
	_same("jurisdictions", region.jurisdictions.size(), after.jurisdictions.size())
	_same("districts", region.neighborhoods.size(), after.neighborhoods.size())
	_same("road links", region.road_links.map(func(link): return link.id), after.road_links.map(func(link): return link.id))
	_same("road nodes", region.road_nodes.size(), after.road_nodes.size())
	_same("next road link id", region.next_road_link_id, after.next_road_link_id)
	_same("infill state", region.infill_state, after.infill_state)
	if region.infill_state != after.infill_state:
		for key in region.infill_state:
			if region.infill_state[key] != after.infill_state.get(key):
				print("  infill %s: %s vs %s" % [key, region.infill_state[key], after.infill_state.get(key)])
		for key in after.infill_state:
			if not region.infill_state.has(key):
				print("  infill %s only after: %s" % [key, after.infill_state[key]])
	_same("day", region.current_day_key, after.current_day_key)
	_same("clock", built.clock.unix_seconds, loaded.clock.unix_seconds)
	for index in range(mini(region.neighborhoods.size(), after.neighborhoods.size())):
		var a = region.neighborhoods[index]
		var b = after.neighborhoods[index]
		if a.population != b.population or a.jobs != b.jobs or a.buildings.size() != b.buildings.size() or (a.street_layout == null) != (b.street_layout == null):
			errors.append("District %d changed: %d/%d people, %d/%d buildings" % [index, a.population, b.population, a.buildings.size(), b.buildings.size()])
		if a.street_layout != null and b.street_layout != null and (a.street_layout.edges != b.street_layout.edges or a.street_layout.blocks.size() != b.street_layout.blocks.size()):
			errors.append("District %d streets changed" % index)
	_same("shared objects", _shared(region), _shared(after))
	_same("terrain size", Vector2i(region.terrain.width, region.terrain.height), Vector2i(after.terrain.width, after.terrain.height))
	_same("rivers", region.terrain.rivers.size(), after.terrain.rivers.size())
	_same("lakes", region.terrain.lakes.size(), after.terrain.lakes.size())
	_same("generated provinces", region.terrain.world.generated.size(), after.terrain.world.generated.size())
	var probes := 0
	var differing := 0
	var center: Vector2 = region.cities[region.start_city_id].center_km
	for index in range(200):
		var point: Vector2 = center + Vector2.from_angle(index * 2.399) * (index * 0.25)
		probes += 1
		if not is_equal_approx(region.terrain.visual_elevation_at(point), after.terrain.visual_elevation_at(point)) or region.terrain.water_at(point) != after.terrain.water_at(point) or region.terrain.buildable_at(point) != after.terrain.buildable_at(point) or region.jurisdictions[0].contains_point(point) != after.jurisdictions[0].contains_point(point):
			differing += 1
	if differing > 0:
		errors.append("%d of %d terrain probes differ after loading" % [differing, probes])
	var day: Dictionary = DayCalculator.advance_day(after, after.current_day_key + 1, loaded.flow, loaded.traffic_state)
	if day.is_empty():
		errors.append("The next day did not run after loading")
	# A loaded world grows again: join one of the towns the first join found.
	var next := -1
	for city_id in after.inhabited_city_ids:
		if Unlocks.status(after, city_id) == Unlocks.DISCOVERED:
			next = city_id
			break
	after.dev_mode = true
	var again: Dictionary = RoadRebuild.edit(after, loaded.traffic_state, loaded.clock.unix_seconds, loaded.flow, {"kind": "join_city", "city_id": next})
	if not again.get("edit_failed", false):
		again = RoadRebuild.edit(again.region, again.traffic_state, loaded.clock.unix_seconds, again.flow, {"kind": "explore", "city_id": next})
	if again.get("edit_failed", false) or not again.errors.is_empty():
		errors.append("Joining after loading failed: %s" % again.get("reason", again.get("errors")))
	else:
		print("Joined %s after loading: %d provinces" % [after.cities[next].name, again.region.provinces.size()])
	DirAccess.remove_absolute(ProjectSettings.globalize_path(PATH))
	_finish(errors)


## How many objects are reached from more than one place (street layouts held
## by a district and by its development candidate, say).
static func _shared(region) -> int:
	var seen: Dictionary = {}
	var shared := [0]
	var walk := func(walk, value) -> void:
		if value is Object and value != null and value.get_script() != null:
			if value.get_script().resource_path.ends_with("terrain_data.gd"):
				return
			if seen.has(value.get_instance_id()):
				shared[0] += 1
				return
			seen[value.get_instance_id()] = true
			for property in value.get_property_list():
				if int(property.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE and not property.name.ends_with("_cache"):
					walk.call(walk, value.get(property.name))
		elif value is Array:
			for item in value:
				walk.call(walk, item)
		elif value is Dictionary:
			for key in value:
				walk.call(walk, value[key])
	walk.call(walk, region)
	return shared[0]


func _same(label: String, before, after) -> void:
	if before != after:
		errors.append("%s differ after loading: %s vs %s" % [label, str(before).left(120), str(after).left(120)])


func _finish(found) -> void:
	if not found.is_empty():
		push_error("; ".join(found))
	quit(1 if not found.is_empty() else 0)
