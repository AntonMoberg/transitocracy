extends SceneTree
## Waits at signs and lights are part of travel times: they follow the controls
## the cars obey and the traffic, and change routes and who drives.

const TestWorld = preload("res://tests/test_world.gd")
const Traffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const Day = preload("res://scripts/simulation/multiscale_day_calculator.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const Delays = preload("res://scripts/simulation/junction_delays.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const ModeChoice = preload("res://scripts/simulation/mode_choice.gd")
const TripChoices = preload("res://scripts/simulation/trip_choices.gd")
var failures := 0


func _initialize() -> void:
	_check_waits()
	var setup: Dictionary = TestWorld.build(1729)
	var region = setup.region
	var state = Traffic.new_day(region, setup.flow, setup.traffic_state.day_key * 86400)
	Traffic.set_focus(state, region.start_city_id)
	var lost := 0.0
	var driven := 0.0
	var driving: PackedVector2Array = RoadGraph.driving_costs(region)
	var usual: PackedVector2Array = Delays.usual(region)
	for index in range(usual.size()):
		_check(usual[index].x >= 0.0 and usual[index].y >= 0.0, "no junction gives time back")
		_check(state.free_link_costs[index].is_equal_approx(driving[index] + usual[index]), "a road takes its drive and its waits")

	# A day with nothing changed keeps its travel times: no drift from day to day.
	var before: float = _trip_minutes(region, setup.flow)
	Traffic.advance(region, setup.flow, state, (state.day_key + 1) * 86400, Traffic.DAY)
	for index in range(usual.size()):
		for direction in range(2):
			var cars: float = state.profile.hourly_served[17][index][direction]
			driven += cars * driving[index][direction]
			lost += cars * (state.profile.hourly_link_times[17][index][direction] - driving[index][direction])
	print("At 17:00 main-road drivers spend %.0f%% of their time at junctions and in queues" % (100.0 * lost / (lost + driven)))
	_check(lost > driven * 0.05 and lost < driven * 1.0, "junctions take a noticeable but sane part of a drive")
	var next: Dictionary = Day.advance_day(region, state.day_key + 1, setup.flow, Traffic.fork_for_day(state))
	region = next.region
	var after: float = _trip_minutes(region, next.flow)
	print("Average trip: %.2f minutes on day one, %.2f the day after" % [before, after])
	_check(absf(after - before) < before * 0.25, "travel times do not jump overnight")

	# Make the town's busiest crossings all-way stops: it shows the same minute...
	state = next.traffic_state
	Traffic.set_focus(state, region.start_city_id)
	var noon: int = state.day_key * 86400 + 12 * 3600
	Traffic.advance(region, next.flow, state, noon, Traffic.MINUTE)
	var kept: Array = region.junction_controls
	var changed: Array = []
	var controls: PackedStringArray = Junctions.all(region)
	for index in range(region.road_nodes.size()):
		if region.road_nodes[index].city_id == region.start_city_id and controls[index] in [Junctions.SIGNALS, Junctions.STOP]:
			changed.append({"point": region.road_nodes[index].position_km, "control": Junctions.ALL_STOP, "main": Vector2.ZERO})
	var quick: PackedVector2Array = Delays.now(state.junction_waits, state.last_served)
	var started: int = Time.get_ticks_usec()
	Junctions.restore(region, changed)
	Traffic._prepare_junctions(region, state)
	print("%d junctions changed in %.1f ms" % [changed.size(), (Time.get_ticks_usec() - started) / 1000.0])
	var slow: PackedVector2Array = Delays.now(state.junction_waits, state.last_served)
	_check(slow != quick, "a new control changes the wait at once")
	# ... and in routes and choices the next day.
	var routes = state.paths_by_mode[0]
	var shares: float = _car_share(region, next.flow)
	Traffic.advance(region, next.flow, state, (state.day_key + 1) * 86400, Traffic.DAY)
	var stopped: Dictionary = Day.advance_day(region, state.day_key + 1, next.flow, Traffic.fork_for_day(state))
	var moved := 0
	var pairs := 0
	for origin in range(routes.Count):
		for destination in range(routes.Count):
			if origin != destination and not routes.Path(origin, destination).is_empty():
				pairs += 1
				moved += 1 if routes.Path(origin, destination) != stopped.traffic_state.paths_by_mode[0].Path(origin, destination) else 0
	print("All-way stops everywhere: %d of %d routes changed, trips take %.2f minutes (were %.2f), car share %.4f (was %.4f)" % [moved, pairs, _trip_minutes(stopped.region, stopped.flow), after, _car_share(stopped.region, stopped.flow), shares])
	_check(moved > 0, "some drivers go another way")

	# Slower roads mean fewer drivers.
	for origin in range(region.travel_times.size()):
		for destination in range(region.travel_times.size()):
			region.travel_times[origin][destination] += 5.0
	_check(_car_share(region, next.flow) < shares - 0.01, "longer drives make some walk or cycle")

	# The same control asked for again gives the same answer.
	Junctions.restore(region, kept)
	var first: PackedVector2Array = Delays.usual(region)
	region.remove_meta(Delays.CACHE)
	_check(Delays.usual(region) == first, "waits kept from the last survey equal fresh ones")
	print("Junction delays: %s" % ("PASS" if failures == 0 else "%d FAILED" % failures))
	quit(failures)


## Signs suit quiet junctions, lights busy ones.
func _check_waits() -> void:
	var row: Array = []
	for traffic in [100.0, 400.0, 800.0, 1200.0, 1600.0]:
		row.append([traffic, snappedf(Lanes.wait_seconds(Lanes.GIVE_WAY, 1, traffic), 0.1), snappedf(Lanes.wait_seconds(Lanes.HALT, 1, traffic), 0.1), snappedf(Lanes.wait_seconds(Lanes.HALT_ALL, 1, traffic), 0.1), snappedf(Lanes.wait_seconds(Lanes.LIGHT, 1, traffic), 0.1)])
	print("Seconds a side road waits [main road cars/h, yield, stop, all-way, lights]: %s" % [row])
	for entry in row:
		_check(entry[1] < entry[2], "a yield is quicker than a stop")
	_check(row[0][2] < row[0][4], "a stop sign beats lights on a quiet road")
	_check(row[-1][2] > row[-1][4], "lights beat a stop sign on a busy road")
	_check(Lanes.wait_seconds(Lanes.FREE, 0, 2000.0) == 0.0, "the road that goes first never waits")


func _trip_minutes(region, flow) -> float:
	var trips := 0.0
	var minutes := 0.0
	for origin in region.cities[region.start_city_id].neighborhood_ids:
		for destination in range(region.neighborhoods.size()):
			var time: float = region.travel_times[origin][destination]
			if origin != destination and time < 1000.0:
				trips += flow.daily_work_od[origin][destination]
				minutes += flow.daily_work_od[origin][destination] * time
	return minutes / trips


func _car_share(region, flow) -> float:
	return TripChoices.totals(region, TripChoices.daily(region, flow), [region.start_city_id]).car_share


func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)
		print("FAIL: ", message)
