extends SceneTree
## A generated world for tests, cached on disk between runs.
##
## Generating a world takes about ten seconds; loading a saved one takes one
## or two. `build(seed)` returns what RegionSetup.build returns, from a save
## of that world when one exists for the current game scripts (keyed by a
## hash of every script under res://scripts), otherwise it generates the
## world and saves it for the next test. Saves for older scripts are deleted.
## Run as a script it warms the cache: `--script res://tests/test_world.gd -- 1729 8752568`.

const Setup = preload("res://scripts/simulation/region_setup.gd")
const SaveGame = preload("res://scripts/game/save_game.gd")
const DIR := "user://test_worlds"
const TAX := 0.1

static var _hash := ""


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		var large: bool = arg.ends_with("L")
		var seed_value := int(arg.trim_suffix("L"))
		var started := Time.get_ticks_msec()
		var built: Dictionary = build(seed_value, large)
		print("Test world %s ready in %d ms%s" % [arg, Time.get_ticks_msec() - started, "" if built.errors.is_empty() else ": %s" % built.errors])
	quit()


## A fresh copy of the world for `seed_value` (each call loads its own).
## `large`: the compact simulation large states use.
static func build(seed_value: int, large: bool = false) -> Dictionary:
	var path := save_path(seed_value, large)
	if FileAccess.file_exists(path):
		var loaded: Dictionary = SaveGame.load_game(path)
		if not loaded.get("load_failed", false):
			return loaded
	var built: Dictionary = Setup.build(seed_value, TAX, null, large)
	if built.errors.is_empty():
		# Write beside, then rename: parallel tests never read half a file.
		var partial := "%s.%d.part" % [path, OS.get_process_id()]
		if SaveGame.save(built.region, built.clock.unix_seconds, partial).ok:
			DirAccess.rename_absolute(partial, path)
		# Return the world as a later test will see it: loaded from the save.
		if FileAccess.file_exists(path):
			return SaveGame.load_game(path)
	return built


## Where the world for this seed and the current scripts is saved.
static func save_path(seed_value: int, large: bool = false) -> String:
	return "%s/%d%s_%s.save" % [DIR, seed_value, "L" if large else "", scripts_hash()]


## A hash of every game script: any change to them makes new worlds. Saves
## made for other scripts are removed.
static func scripts_hash() -> String:
	if not _hash.is_empty():
		return _hash
	var files: PackedStringArray = []
	_collect("res://scripts", files)
	files.sort()
	var context := HashingContext.new()
	context.start(HashingContext.HASH_MD5)
	for file in files:
		context.update(file.to_utf8_buffer())
		context.update(FileAccess.get_file_as_bytes(file))
	_hash = context.finish().hex_encode().left(12)
	DirAccess.make_dir_recursive_absolute(DIR)
	for old in DirAccess.get_files_at(DIR):
		if not old.contains(_hash):
			DirAccess.remove_absolute("%s/%s" % [DIR, old])
	return _hash


static func _collect(dir: String, out: PackedStringArray) -> void:
	for file in DirAccess.get_files_at(dir):
		if file.ends_with(".gd") or file.ends_with(".gdshader"):
			out.append("%s/%s" % [dir, file])
	for sub in DirAccess.get_directories_at(dir):
		_collect("%s/%s" % [dir, sub], out)
