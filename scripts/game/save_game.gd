extends RefCounted
## Save and load (docs/level_views_plan.md, 7b step 5). The province world
## depends on play order (which towns were joined when, rivers settled as the
## world grew), so a save holds the whole world, not just its seed.
##
## The world's object graph (RegionData and the data objects it holds) is
## encoded to plain values: an object becomes a dictionary of its script
## variables tagged with its script and an id, so objects held in two places
## (a street layout shared by a district and its plan) come back shared.
## Derived and pure parts are not stored but rebuilt on load: noise and the
## world field (from the seed), land and shore queries and water exclusions
## (from the saved outlines), and caches. Traffic and trip flows are
## recomputed from the loaded world.

const RoadRebuild = preload("res://scripts/simulation/road_rebuild.gd")
const LandQuery = preload("res://scripts/simulation/land_query.gd")
const ShoreQuery = preload("res://scripts/simulation/shore_query.gd")
const WorldField = preload("res://scripts/world/world_field.gd")
const WorldTerrain = preload("res://scripts/world/world_terrain.gd")
const CalendarClock = preload("res://scripts/simulation/calendar_clock.gd")

## 2: streets on their current rights of way (local 20 m, collector 22 m);
## worlds saved before cannot be read.
const FORMAT := 2
const DEFAULT_PATH := "user://saves/world.save"
## Region properties that are caches, rebuilt on demand.
const SKIPPED := ["street_spatial_cache", "road_corridor_cache", "neighborhood_spatial_cache", "development_area_cache", "street_section_edits"]
## Terrain properties rebuilt on load.
const REBUILT := ["detail_noise", "visual_relief_noise", "visual_detail_noise", "visual_gully_noise", "climate_noise", "vegetation_noise", "ground_noise", "shore_query", "water_exclusions"]

const OBJECT := "__object"
const REF := "__ref"
const LAND := "__land_query"
const FIELD := "__world_field"
const ARRAY := "__array"


static func save(region, unix_seconds: int, path: String = DEFAULT_PATH) -> Dictionary:
	var started: int = Time.get_ticks_msec()
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var data: Dictionary = {
		"format": FORMAT,
		"saved_at": Time.get_datetime_string_from_system(),
		"unix_seconds": unix_seconds,
		"region": _encode(region, {}),
	}
	var file := FileAccess.open_compressed(path, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	if file == null:
		return {"ok": false, "reason": "Could not write %s (%s)." % [path, error_string(FileAccess.get_open_error())]}
	file.store_var(data)
	file.close()
	return {"ok": true, "reason": "", "path": path, "ms": Time.get_ticks_msec() - started}


static func exists(path: String = DEFAULT_PATH) -> bool:
	return FileAccess.file_exists(path)


## Reads a save and rebuilds the simulation for it. Returns what
## Deletes the save at `path`: {ok, reason}.
static func delete(path: String = DEFAULT_PATH) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {"ok": true, "reason": ""}
	var error: Error = DirAccess.remove_absolute(ProjectSettings.globalize_path(path))
	return {"ok": error == OK, "reason": "" if error == OK else "Could not delete the save (%s)." % error_string(error)}


## RegionSetup.build returns: region, flow, traffic_state, clock, errors.
static func load_game(path: String = DEFAULT_PATH) -> Dictionary:
	var file := FileAccess.open_compressed(path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	if file == null:
		return {"load_failed": true, "errors": PackedStringArray(["Could not read the save (%s)." % error_string(FileAccess.get_open_error())])}
	var data = file.get_var()
	file.close()
	if not data is Dictionary or int(data.get("format", 0)) != FORMAT:
		return {"load_failed": true, "errors": PackedStringArray(["This save was made by another version and cannot be read."])}
	var region = _decode(data.region, {})
	_rebuild(region)
	var clock = CalendarClock.new()
	clock.unix_seconds = int(data.unix_seconds)
	var built: Dictionary = RoadRebuild.build(region, null, clock.unix_seconds, [], null, false, true, true)
	return {"region": built.region, "flow": built.flow, "traffic_state": built.traffic_state, "clock": clock, "errors": built.errors}


static func _rebuild(region) -> void:
	var terrain = region.terrain
	if terrain == null:
		return
	var field = WorldField.new(region.generation_seed)
	var fresh = WorldTerrain.create(field)
	for property in REBUILT:
		if property.ends_with("_noise"):
			terrain.set(property, fresh.get(property))
	terrain.world["field"] = field
	terrain.shore_query = ShoreQuery.new(terrain.shorelines)
	terrain.water_exclusions = load("res://scripts/simulation/water_exclusions.gd").new(terrain)


# --- Encoding -----------------------------------------------------------------

static func _encode(value, ids: Dictionary):
	match typeof(value):
		TYPE_OBJECT:
			if value == null:
				return null
			var key: int = value.get_instance_id()
			if ids.has(key):
				return {REF: ids[key]}
			var script = value.get_script()
			if script == null:
				return null # engine objects (noise, mutexes) are rebuilt
			var id: int = ids.size()
			ids[key] = id
			if script == LandQuery:
				return {LAND: value.polygon, "id": id}
			if script == WorldField:
				return {FIELD: value.seed_value, "id": id}
			var fields: Dictionary = {}
			var skipped: Array = SKIPPED + (REBUILT if script.resource_path.ends_with("terrain_data.gd") else [])
			for property in value.get_property_list():
				if int(property.usage) & PROPERTY_USAGE_SCRIPT_VARIABLE and not skipped.has(property.name):
					fields[property.name] = _encode(value.get(property.name), ids)
			return {OBJECT: script.resource_path, "id": id, "fields": fields}
		TYPE_ARRAY:
			var items: Array = []
			items.resize(value.size())
			for index in range(value.size()):
				items[index] = _encode(value[index], ids)
			if value.is_typed():
				var item_script = value.get_typed_script()
				return {ARRAY: [value.get_typed_builtin(), value.get_typed_class_name(), item_script.resource_path if item_script != null else ""], "items": items}
			return items
		TYPE_DICTIONARY:
			var result: Dictionary = {}
			for entry in value:
				if entry is String and entry == "field" and value[entry] is Object and value[entry].get_script() == WorldField:
					continue # the terrain's world field, rebuilt from the seed
				result[_encode(entry, ids)] = _encode(value[entry], ids)
			return result
		TYPE_CALLABLE, TYPE_SIGNAL, TYPE_RID:
			return null
	return value


static func _decode(value, objects: Dictionary):
	match typeof(value):
		TYPE_DICTIONARY:
			if value.has(REF):
				return objects[int(value[REF])]
			if value.has(LAND):
				var query = LandQuery.new(value[LAND])
				objects[int(value.id)] = query
				return query
			if value.has(FIELD):
				var field = WorldField.new(int(value[FIELD]))
				objects[int(value.id)] = field
				return field
			if value.has(OBJECT):
				var object = load(String(value[OBJECT])).new()
				objects[int(value.id)] = object
				for property in value.fields:
					_assign(object, property, _decode(value.fields[property], objects))
				return object
			if value.has(ARRAY):
				var spec: Array = value[ARRAY]
				var script = load(spec[2]) if String(spec[2]) != "" else null
				var typed := Array([], int(spec[0]), StringName(spec[1]), script)
				for item in value["items"]:
					typed.append(_decode(item, objects))
				return typed
			var result: Dictionary = value.duplicate() if value.is_typed() else {}
			result.clear()
			for entry in value:
				result[_decode(entry, objects)] = _decode(value[entry], objects)
			return result
		TYPE_ARRAY:
			var result: Array = value.duplicate()
			for index in range(result.size()):
				result[index] = _decode(result[index], objects)
			return result
	return value


## Typed containers keep their declared type: assign into them.
## Fields a newer version removed (e.g. the growth approval state, G4) are
## skipped, so older saves still load.
static func _assign(object, property: String, value) -> void:
	if not property in object:
		return
	var current = object.get(property)
	if current is Array and value is Array and current.is_typed():
		current.assign(value)
	elif current is Dictionary and value is Dictionary and current.is_typed():
		current.assign(value)
	else:
		object.set(property, value)
