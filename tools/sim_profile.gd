extends SceneTree
## Where a minute step and a day's working out spend their time, on a saved
## scaling level (tools/scaling_benchmark.gd builds them).
##
##   Godot_console.exe --path <project> --script res://tools/sim_profile.gd -- [level=region]

const SaveGame = preload("res://scripts/game/save_game.gd")
const RegionSnapshot = preload("res://scripts/simulation/region_snapshot.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")
const Multiscale = preload("res://scripts/simulation/multiscale_traffic.gd")
const LocalStreets = preload("res://scripts/simulation/local_street_traffic.gd")
const JunctionDelays = preload("res://scripts/simulation/junction_delays.gd")


func _initialize() -> void:
	var level := "region"
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("level="):
			level = argument.substr(6)
	var loaded: Dictionary = SaveGame.load_game("user://scaling/%s.save" % level)
	var region = loaded.region
	var flow = loaded.flow
	var state = loaded.traffic_state
	print("%s: neighborhoods %d, links %d, local districts %d" % [level, region.neighborhoods.size(), region.road_links.size(), state.local_districts.size()])
	var day: Dictionary = DayCalculator.advance_day(RegionSnapshot.copy_region(region), region.current_day_key + 1, flow, Multiscale.fork_for_day(state))
	print("day stages (ms): ", _ms(day["timings_us"]))
	var RoadGraph = load("res://scripts/simulation/road_graph.gd")
	var Calc = load("res://scripts/simulation/road_traffic_calculator.gd")
	var started := Time.get_ticks_usec()
	RoadGraph.route_pairs(region, RoadGraph.free_flow_costs(region), [], false)
	print("route_pairs (times): %.0f ms" % ((Time.get_ticks_usec() - started) / 1000.0))
	started = Time.get_ticks_usec()
	RoadGraph.route_pairs(region, RoadGraph.free_flow_costs(region), [], true)
	print("route_pairs (paths): %.0f ms" % ((Time.get_ticks_usec() - started) / 1000.0))
	started = Time.get_ticks_usec()
	Calc.generalized_travel_times(region, flow, state.profile)
	print("generalized_travel_times: %.0f ms" % ((Time.get_ticks_usec() - started) / 1000.0))
	started = Time.get_ticks_usec()
	Multiscale._precompute_demand(region, flow, Multiscale.fork_for_day(state))
	print("demand, 24 hours: %.0f ms" % ((Time.get_ticks_usec() - started) / 1000.0))
	var parts: Array = []
	var fresh = load("res://scripts/simulation/multiscale_traffic_state.gd").new()
	fresh.unix_seconds = state.unix_seconds
	fresh.day_key = state.day_key
	fresh.link_ids = state.link_ids
	fresh.queues = state.queues.duplicate()
	started = Time.get_ticks_usec()
	fresh.free_link_costs = RoadGraph.free_flow_costs(region)
	fresh.driving_costs = RoadGraph.driving_costs(region)
	parts.append("costs %.0f" % ((Time.get_ticks_usec() - started) / 1000.0))
	started = Time.get_ticks_usec()
	var routes: Dictionary = RoadGraph.route_pairs(region, fresh.free_link_costs, [], true)
	fresh.free_pair_times = routes.times
	fresh.paths_by_mode[0] = routes.paths
	parts.append("routes %.0f" % ((Time.get_ticks_usec() - started) / 1000.0))
	started = Time.get_ticks_usec()
	Multiscale._prepare_junctions(region, fresh)
	parts.append("junctions %.0f" % ((Time.get_ticks_usec() - started) / 1000.0))
	started = Time.get_ticks_usec()
	fresh.profile = Multiscale._new_profile(region, fresh)
	parts.append("profile %.0f" % ((Time.get_ticks_usec() - started) / 1000.0))
	started = Time.get_ticks_usec()
	Multiscale._precompute_demand(region, flow, fresh)
	parts.append("demand %.0f" % ((Time.get_ticks_usec() - started) / 1000.0))
	started = Time.get_ticks_usec()
	LocalStreets.prepare(region, fresh, state)
	parts.append("local streets %.0f" % ((Time.get_ticks_usec() - started) / 1000.0))
	print("new day parts (ms): ", ", ".join(parts))
	var layers: Dictionary = Multiscale.layers_for(region, state)
	var inside := 0
	for link in region.road_links:
		if load("res://scripts/simulation/sim_layers.gd").coarse_group_for_link(region, layers, link.from_node_id, link.to_node_id) >= 0:
			inside += 1
	print("links inside cities out of focus: %d of %d; groups %d" % [inside, region.road_links.size(), layers.gateways.size()])
	var hour_start: int = region.current_day_key * 86400 + 17 * 3600
	Multiscale.advance(region, flow, state, hour_start, Multiscale.HOUR)
	state.cached_hour = -1
	Multiscale._build_hour(region, flow, state, Multiscale.MINUTE, 17)
	while LocalStreets.prepare_hour(region, flow, state, 1000000):
		pass
	LocalStreets.advance_to(region, flow, state, hour_start + 1) # the streets' hour loaded
	var links := 0
	var streets := 0
	var waits := 0
	for minute in range(30):
		started = Time.get_ticks_usec()
		JunctionDelays.now(state.junction_waits, state.last_served)
		waits += Time.get_ticks_usec() - started
		started = Time.get_ticks_usec()
		Multiscale._advance_links(region, flow, state, 17, 60)
		links += Time.get_ticks_usec() - started
		state.unix_seconds += 60
		started = Time.get_ticks_usec()
		LocalStreets.advance_to(region, flow, state, state.unix_seconds)
		streets += Time.get_ticks_usec() - started
	print("minute step (ms): links %.2f (of it junction waits %.2f), local streets %.2f" % [links / 30000.0, waits / 30000.0, streets / 30000.0])
	quit(0)


func _ms(timings: Dictionary) -> String:
	var parts: Array = []
	for key in timings:
		parts.append("%s %.0f" % [key, timings[key] / 1000.0])
	return ", ".join(parts)
