extends SceneTree
## Why placed districts are or are not growing, from a save: for each
## district still laying out its streets, its state, whether it counts as
## joined to the roads, its growth step, buildings by state and the town's
## demand and daily growth budget; then a few simulated days with the
## buildings it starts. -- path=user://saves/world.save days=5
const SaveGame = preload("res://scripts/game/save_game.gd")
const Director = preload("res://scripts/simulation/growth_director.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")

func _initialize() -> void:
	var path: String = SaveGame.DEFAULT_PATH
	var days := 5
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("path="): path = argument.substr(5)
		elif argument.begins_with("days="): days = int(argument.substr(5))
	var loaded: Dictionary = SaveGame.load_game(path)
	if loaded.get("load_failed", false):
		print("LOAD FAILED: %s" % loaded.errors)
		quit(1)
		return
	var region = loaded.region
	var flow = loaded.flow
	var state = loaded.traffic_state
	_report(region)
	for day in range(days):
		var result: Dictionary = DayCalculator.advance_day(region, region.current_day_key + 1, flow, state)
		region = result.get("region", region)
		flow = result.flow
		state = result.traffic_state
		print("-- after day %d" % (day + 1))
		_report(region)
	quit(0)

func _report(region) -> void:
	var budgets: Dictionary = Director.growth_budgets(region)
	var cities: Dictionary = {}
	for n in region.neighborhoods:
		var layout = n.street_layout
		var plan = n.development_plan
		if layout == null or plan == null or n.initially_developed or plan.completed_phase >= layout.phase_count() and n.households > 0:
			continue
		cities[n.city_id] = true
		var states := {}
		for b in n.buildings: states[b.state] = int(states.get(b.state, 0)) + 1
		var connected: int = region.neighborhood_development_connected[n.id] if n.id < region.neighborhood_development_connected.size() else -1
		print("%s: state %s, connected %d, approved %s, step %d/%d (building %d) '%s', homes %d/%d, jobs %d/%d, buildings %s, model %d, fill %s" % [n.name, n.development_state, connected, n.development_approved, plan.completed_phase, layout.phase_count(), plan.constructing_phase, plan.status, n.households, n.housing_capacity, n.jobs, n.job_capacity, states, n.building_model_version, layout.interior_style])
	for city_id in cities:
		var d: Dictionary = Director.demand(region, city_id)
		print("town %s: demand homes %.2f jobs %.2f (empty homes %.2f, jobs %.2f; %d/%d homes, %d/%d jobs), growing %s, budget %.1f/day, treasury %d" % [region.cities[city_id].name, d.homes, d.jobs, d.empty_homes, d.empty_jobs, d.households, d.home_count, d.jobs_filled, d.workplaces, d.growing, float(budgets.get(city_id, 0.0)), region.jurisdictions[region.city_jurisdiction_ids[city_id]].treasury])
