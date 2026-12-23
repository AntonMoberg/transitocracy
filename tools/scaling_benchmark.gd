extends SceneTree
## How the simulation's costs grow with the size of the town.
##
## Grows the test world's start town by placing districts (the way a player
## does) to a few sizes, built out and lived in at once (as a founded town's
## are: growth alone would take years), saves each (user://scaling/<level>.save,
## kept until --rebuild), and times on each world the work the game does:
##   rebuild   access, trips and traffic after an edit (road_rebuild)
##   copy      copying the region for a worker (each midnight, each edit)
##   day       one game day on the worker (MultiscaleDayCalculator)
##   hour      building an hour's link loads at the minute step
##   streets   preparing the local streets' hour
##   minute    one minute step of the links and streets (mean, rush hour)
##   save      the save file's size
## With --frames (needs a GPU) it also loads each world in the game and
## records the City view's frames at rush hour, 20× and 100×.
## Arguments: -- [levels=base,town2,town3] [--frames] [--rebuild]
## (level `region` also grows every other town: slow to build, about 15 min)
## Run: godot --path . --script res://tools/scaling_benchmark.gd [-- --frames]

const TestWorld = preload("res://tests/test_world.gd")
const SaveGame = preload("res://scripts/game/save_game.gd")
const Templates = preload("res://scripts/simulation/district_templates.gd")
const BuildingInventory = preload("res://scripts/simulation/building_inventory.gd")
const RegionSnapshot = preload("res://scripts/simulation/region_snapshot.gd")
const RoadRebuild = preload("res://scripts/simulation/road_rebuild.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")
const Multiscale = preload("res://scripts/simulation/multiscale_traffic.gd")
const LocalStreets = preload("res://scripts/simulation/local_street_traffic.gd")
const UiFixture = preload("res://tests/ui_fixture.gd")
const GcStats = preload("res://scripts/cs/sim/GcStats.cs")
var gc_stats = GcStats.new()

const SEED := 1729
const DIR := "user://scaling"
## Districts added to the start town (-1: as many as fit) and whether every
## other town grows too.
const LEVELS := {
	"base": [0, false],
	"town2": [15, false],
	"town3": [-1, false],
	"region": [-1, true],
}
const TEMPLATES := ["rect:5x2:4x5", "rect:3x2:4x4", "rect:2x2:4x4"]


class SavedMain:
	extends "res://scripts/main.gd"
	var world_path := ""
	func _ready() -> void:
		set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		get_window().min_size = Vector2i(1024, 700)
		_build_interface()
		_generate_region(SEED, world_path)


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var levels: Array = ["base", "town2", "town3"]
	var frames := false
	var rebuild := false
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("levels="):
			levels = Array(argument.substr(7).split(","))
		elif argument == "--frames":
			frames = true
		elif argument == "--rebuild":
			rebuild = true
	DirAccess.make_dir_recursive_absolute(DIR)
	var rows: Array = []
	for level in levels:
		var path: String = _world(level, rebuild)
		if path.is_empty():
			print("%s: could not be built" % level)
			continue
		var row: Dictionary = _measure(level, path)
		if frames:
			row.merge(await _frames(path))
		rows.append(row)
		print(_format(row))
	print("\n" + "\n".join(rows.map(_format)))
	quit(0)


## The saved world for a level, grown and saved when missing.
func _world(level: String, rebuild: bool) -> String:
	var path := "%s/%s.save" % [DIR, level]
	if FileAccess.file_exists(path) and not rebuild:
		return path
	var built: Dictionary = TestWorld.build(SEED)
	var region = built.region
	var spec: Array = LEVELS[level]
	var started := Time.get_ticks_msec()
	var placed := 0
	var cities: Array[int] = []
	var towns: Array = [region.start_city_id]
	if spec[1]:
		for city in range(region.cities.size()):
			if city != region.start_city_id and region.city_jurisdiction_ids.size() > city and region.city_jurisdiction_ids[city] >= 0:
				towns.append(city)
	for city in towns:
		var wanted: int = int(spec[0]) if city == region.start_city_id else -1
		if wanted == 0:
			continue
		var count: int = _grow(region, city, wanted)
		if count > 0:
			placed += count
			cities.append(city)
	# Built out and lived in, like a founded town's districts.
	for neighborhood in region.neighborhoods:
		if neighborhood.street_layout != null and neighborhood.population == 0:
			_fill(region, neighborhood)
	var state = built.traffic_state
	if placed > 0:
		var rebuilt: Dictionary = RoadRebuild.build(region, state, region.current_day_key * 86400, cities, null, false, true)
		state = rebuilt.traffic_state
	print("%s: placed %d districts in %d ms" % [level, placed, Time.get_ticks_msec() - started])
	if not SaveGame.save(region, built.clock.unix_seconds, path).ok:
		return ""
	return path


## Places districts in a town until `wanted` are placed (-1: until none fit).
func _grow(region, city: int, wanted: int) -> int:
	var was_dev: bool = region.dev_mode
	region.dev_mode = true
	var box: Rect2 = region.jurisdictions[region.city_jurisdiction_ids[city]].bounds_km
	var placed := 0
	for template_id in TEMPLATES:
		var y: float = box.position.y
		while y < box.end.y:
			var x: float = box.position.x
			while x < box.end.x:
				if wanted >= 0 and placed >= wanted:
					region.dev_mode = was_dev
					return placed
				if region.city_id_at_point(Vector2(x, y)) == city:
					var placement: Dictionary = Templates.snap(region, city, template_id, Vector2(x, y), 0)
					if Templates.check(region, city, placement).is_empty() and Templates.apply(region, city, placement).get("ok", false):
						placed += 1
				x += 0.35
			y += 0.35
	region.dev_mode = was_dev
	return placed


## Every planned building of a district finished and lived in.
func _fill(region, neighborhood) -> void:
	neighborhood.initially_developed = true
	var last_phase := 1
	for phase in neighborhood.street_layout.phases:
		last_phase = maxi(last_phase, int(phase))
	if neighborhood.development_plan != null:
		preload("res://scripts/simulation/street_network.gd").open_phase(region, neighborhood, last_phase)
	for building in neighborhood.buildings:
		building.state = "Complete"
	BuildingInventory.refresh_capacity(neighborhood)
	# As many homes and jobs as the town's founding districts have on
	# average: the buildings are scaled (their shapes stay) so a grown town
	# carries a city's trips.
	var homes := 0.0
	var jobs := 0.0
	var founding := 0
	for other in region.neighborhoods:
		if other.city_id == neighborhood.city_id and other.street_layout != null and other.population > 0:
			homes += other.housing_capacity
			jobs += other.job_capacity
			founding += 1
	if founding > 0:
		var home_scale: float = homes / founding / maxf(1.0, neighborhood.housing_capacity)
		var job_scale: float = jobs / founding / maxf(1.0, neighborhood.job_capacity)
		for building in neighborhood.buildings:
			building.housing = roundi(building.housing * home_scale)
			building.jobs = roundi(building.jobs * job_scale)
		BuildingInventory.refresh_capacity(neighborhood)
	neighborhood.households = roundi(neighborhood.housing_capacity * 0.8)
	BuildingInventory.set_jobs(neighborhood, roundi(neighborhood.job_capacity * 0.75))
	neighborhood.population = roundi(neighborhood.households * 2.3)
	BuildingInventory.allocate_occupancy(neighborhood)


func _measure(level: String, path: String) -> Dictionary:
	var loaded: Dictionary = SaveGame.load_game(path)
	var region = loaded.region
	var row := {"level": level}
	var town := 0
	var developed := 0
	for neighborhood in region.neighborhoods:
		if neighborhood.street_layout != null:
			developed += 1
			if neighborhood.city_id == region.start_city_id:
				town += 1
	row["town"] = town
	row["districts"] = developed
	row["links"] = region.road_links.size()
	var people := 0
	var jobs := 0
	for neighborhood in region.neighborhoods:
		people += neighborhood.population
		jobs += neighborhood.jobs
	row["people"] = people
	row["jobs"] = jobs
	row["save MB"] = FileAccess.get_file_as_bytes(path).size() / 1048576.0
	var started := Time.get_ticks_usec()
	var copy = RegionSnapshot.copy_region(region)
	row["copy"] = (Time.get_ticks_usec() - started) / 1000.0
	copy = null
	started = Time.get_ticks_usec()
	var rebuilt: Dictionary = RoadRebuild.build(region, loaded.traffic_state, region.current_day_key * 86400, [region.start_city_id], null, false, false)
	row["rebuild"] = (Time.get_ticks_usec() - started) / 1000.0
	var flow = loaded.flow
	var state = loaded.traffic_state
	started = Time.get_ticks_usec()
	var day: Dictionary = DayCalculator.advance_day(RegionSnapshot.copy_region(region), region.current_day_key + 1, flow, Multiscale.fork_for_day(state))
	row["day"] = (Time.get_ticks_usec() - started) / 1000.0
	# The minute step through the evening rush, as the game runs it: an hour's
	# link loads, the streets' hour, then its minutes.
	var hour_start: int = region.current_day_key * 86400 + 17 * 3600
	Multiscale.advance(region, flow, state, hour_start, Multiscale.HOUR)
	state.cached_hour = -1
	started = Time.get_ticks_usec()
	Multiscale._build_hour(region, flow, state, Multiscale.MINUTE, 17)
	row["hour"] = (Time.get_ticks_usec() - started) / 1000.0
	started = Time.get_ticks_usec()
	while LocalStreets.prepare_hour(region, flow, state, 1000000):
		pass
	row["streets"] = (Time.get_ticks_usec() - started) / 1000.0
	started = Time.get_ticks_usec()
	for minute in range(30):
		Multiscale.advance(region, flow, state, hour_start + (minute + 1) * 60, Multiscale.MINUTE, true)
	row["minute"] = (Time.get_ticks_usec() - started) / 30000.0
	return row


## Frames in the City view at rush hour, 20× and 100× (ms).
func _frames(path: String) -> Dictionary:
	root.size = Vector2i(1400, 1000)
	Engine.max_fps = 60
	root.mouse_passthrough = true
	var main := SavedMain.new()
	main.world_path = path
	root.add_child(main)
	while main.generation_start_pending or main.generation_thread != null or main.generation_render_pending:
		await process_frame
	main.playing = false
	main._navigate_to(main.region.city_jurisdiction_ids[main.region.start_city_id])
	for i in range(30):
		await process_frame
	main.view_toggle.button_pressed = true
	var view = main.city_view
	var waited := Time.get_ticks_msec()
	while not view.is_ready() and Time.get_ticks_msec() - waited < 60000:
		await process_frame
	view.look_at_km(main.region.cities[main.region.start_city_id].center_km, 0.35)
	for i in range(60):
		await process_frame
	main._set_speed(3)
	while fposmod(main.calendar_clock.unix_seconds / 3600.0, 24.0) < 16.5:
		await process_frame
	var result := {}
	for speed in [3, 4]:
		main._set_speed(speed)
		for i in range(30):
			await process_frame
		var times: Array = []
		var cars: Array = []
		var counted := 0
		var last := Time.get_ticks_usec()
		var started := Time.get_ticks_msec()
		var game_from: int = main.traffic_state.unix_seconds
		var sim: Array = []
		var publish: Array = []
		main.sim_runner.longest_usec = 0
		main.sim_runner.pieces = {}
		main.sim_runner.measure = true
		main.sim_runner.ends = {}
		var credits: Array = []
		var at_midnight := 0
		var gc_from: Dictionary = gc_stats.Now()
		while Time.get_ticks_msec() - started < 6000:
			await process_frame
			var now := Time.get_ticks_usec()
			times.append((now - last) / 1000.0)
			if (now - last) > 25000:
				# A slow frame: what the game's own frame work took in it.
				print("SLOW %.1f ms at %.2f h: process %.1f (handoff %.1f, sync %.1f), sim wait %.1f, publish %.1f, cars %.1f" % [(now - last) / 1000.0, fposmod(main.traffic_state.unix_seconds / 3600.0, 24.0), main.last_process_us / 1000.0, main.last_handoff_us / 1000.0, main.last_sync_us / 1000.0, main.last_sim_wait_us / 1000.0, main.last_publish_us / 1000.0, view.cars_node.last_step_usec / 1000.0])
			cars.append(view.cars_node.last_step_usec / 1000.0)
			counted = maxi(counted, view.cars_node.count)
			sim.append(main.last_sim_wait_us / 1000.0)
			publish.append(main.last_publish_us / 1000.0)
			credits.append(main.simulation_credit)
			if main.traffic_state.unix_seconds >= (main.traffic_state.day_key + 1) * 86400:
				at_midnight += 1
			last = now
		var gc_to: Dictionary = gc_stats.Now()
		var seconds: float = (Time.get_ticks_msec() - started) / 1000.0
		var slow := 0
		for t in times:
			if t > 25.0: slow += 1
		times.sort()
		cars.sort()
		var name: String = ["", "", "", "20×", "100×"][speed]
		# A C# garbage collection stops the main thread too.
		result[name + " C# garbage MB/s"] = (gc_to.allocated_mb - gc_from.allocated_mb) / seconds
		result[name + " collections"] = "%d/%d/%d" % [gc_to.gen0 - gc_from.gen0, gc_to.gen1 - gc_from.gen1, gc_to.gen2 - gc_from.gen2]
		result[name + " collection pause"] = gc_to.pause_ms - gc_from.pause_ms
		result[name + " frames over 25 ms"] = slow
		result[name + " p50"] = times[times.size() / 2]
		result[name + " p95"] = times[times.size() * 19 / 20]
		result[name + " max"] = times[-1]
		result[name + " car step"] = cars[cars.size() / 2]
		result[name + " car step max"] = cars[-1]
		result[name + " cars"] = counted
		sim.sort()
		result[name + " sim wait"] = sim[sim.size() / 2]
		result[name + " sim wait p95"] = sim[sim.size() * 19 / 20]
		result[name + " sim wait max"] = sim[-1]
		publish.sort()
		result[name + " publish"] = publish[publish.size() / 2]
		credits.sort()
		print("RUNS %s ends %s frames %d at midnight %d credit p50 %.0f p95 %.0f" % [name, main.sim_runner.ends, times.size(), at_midnight, credits[credits.size()/2], credits[credits.size()*19/20]])
		for kind in main.sim_runner.pieces:
			var d: Array = Array(main.sim_runner.pieces[kind])
			d.sort()
			var over := 0
			for v in d:
				if v > 5000: over += 1
			print("PIECE %s %s n %d p50 %.1f p95 %.1f max %.1f over5ms %d" % [name, kind, d.size(), d[d.size()/2]/1000.0, d[d.size()*19/20]/1000.0, d[-1]/1000.0, over])
		result[name + " longest piece"] = "%.1f %s" % [main.sim_runner.longest_usec / 1000.0, main.sim_runner.longest_kind]
		# Game seconds a real second, against the speed's (1200 at 20×, 6000 at 100×).
		result[name + " rate"] = float(main.traffic_state.unix_seconds - game_from) / ((Time.get_ticks_msec() - started) / 1000.0)
	main.queue_free()
	await process_frame
	return result


func _format(row: Dictionary) -> String:
	var parts: Array = []
	for key in row:
		var value = row[key]
		parts.append("%s %s" % [key, ("%.1f" % value) if value is float else str(value)])
	return ", ".join(parts)
