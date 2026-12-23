extends SceneTree
## People walk the sidewalks and cross by the signs and lights, and cyclists
## ride along the kerb, in the simulation's numbers; nothing drives into them.

const UiFixture = preload("res://tests/ui_fixture.gd")
const Traffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const FootTraffic = preload("res://scripts/simulation/foot_traffic.gd")
const Footways = preload("res://scripts/ui/footways.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const Routes = preload("res://scripts/simulation/transit_routes.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const LineSmoke = preload("res://tests/transit_line_smoke.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1280, 800)
	_check(FootTraffic.on_foot(0.6) > 0.7 and FootTraffic.on_foot(4.0) < 0.2, "short ways are walked, long ones cycled")
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var region = main.region
	var city: int = region.start_city_id
	for spec in [[TransitNetwork.BUS, 6], [TransitNetwork.TRAM, 5]]:
		var stops: Array = []
		var places: Array = []
		for point in LineSmoke.stop_points_across(region, city, spec[1], spec[0]):
			var stop: Dictionary = TransitNetwork.add_stop(region, spec[0], TransitNetwork.snap_stop(region, point, city, spec[0]))
			stops.append(int(stop.id))
			places.append(stop.point)
		var plan: Dictionary = TransitNetwork.plan_line(region, spec[0], places, false, 4.0, [], stops)
		if plan.ok:
			TransitNetwork.add_line(region, plan.line, 0)
	main._navigate_to(region.city_jurisdiction_ids[city])
	main.set_3d_view(true)
	var view = main.city_view
	var deadline: int = Time.get_ticks_msec() + 90000
	while (view.cars_node == null or not view.cars_node.people.ready_to_walk or view.foot_traffic.walking.is_empty()) and Time.get_ticks_msec() < deadline:
		view.distance = 400.0
		await process_frame
	_check(view.cars_node != null and view.cars_node.people.ready_to_walk, "the City view lays out sidewalks")
	if failures > 0:
		quit(failures)
		return
	var state = main.traffic_state
	Traffic.advance(region, main.flow_profile, state, state.day_key * 86400 + 17 * 3600 + 1800, Traffic.MINUTE)
	var by_hour: Dictionary = {}
	var counted := FootTraffic.new()
	for hour in [3, 12, 17]:
		_check(counted.update(region, main.flow_profile, city, hour), "the hour is counted")
		by_hour[hour] = [_sum(counted.walking), _sum(counted.cycling)]
	print("Out walking and cycling at 3:00 %s, 12:00 %s, 17:00 %s" % [by_hour[3], by_hour[12], by_hour[17]])
	_check(by_hour[17][0] > 30.0 and by_hour[3][0] < by_hour[17][0] * 0.3, "people are out in the afternoon, not at night")
	var layer = view.cars_node
	main.process_mode = Node.PROCESS_MODE_DISABLED # on our clock now
	layer.pace = 1.0
	layer.view_camera = null # cars on every street, not only in the camera's window
	layer.region = region
	layer.local_districts = state.local_districts
	layer.road_sample = func(index: int, _link) -> Vector4:
		return Vector4(state.last_served[index].x, state.last_served[index].y, state.queues[index].x, state.queues[index].y)
	_check_ways(layer.people.ways, layer.lanes)
	layer.people.targets = counted.walking
	layer.bikes.target = by_hour[17][1]
	var with: Dictionary = _watch(layer, 6000, "this many people")
	_check(absf(with.people - by_hour[17][0]) < by_hour[17][0] * 0.15 + 3.0, "as many people as simulated")
	_check(absf(with.bikes - by_hour[17][1]) < by_hour[17][1] * 0.2 + 3.0, "as many cyclists as simulated")
	# A crowd.
	for index in range(layer.people.targets.size()):
		layer.people.targets[index] = layer.people.targets[index] * 4.0
	layer.people.targets = layer.people.targets # the core takes a copy
	layer.bikes.target *= 3.0
	_watch(layer, 6000, "a crowd")
	layer.show_people(false)
	_check(layer.people.count == 0 and layer.bikes.count == 0, "nobody is left once out of sight")
	var without: Dictionary = _watch(layer, 3000, "nobody")
	_check(with.standing < without.standing + 0.15, "cars still get through")
	print("People: %s" % ("PASS" if failures == 0 else "%d FAILED" % failures))
	quit(failures)


func _check_ways(ways, lanes) -> void:
	var crosswalks := 0
	var lone := 0
	var longest := 0.0
	for walk in ways.walks:
		if walk.way < 0:
			crosswalks += 1
			longest = maxf(longest, walk.length)
	for corner in ways.corner_walks:
		lone += 1 if corner.size() < 2 else 0
	print("%d sidewalks, %d crosswalks (longest %.0f m), %d corners, %d with one way to go" % [ways.walks.size() - crosswalks, crosswalks, longest, ways.corner_walks.size(), lone])
	_check(crosswalks > 200 and longest < 45.0, "crosswalks join the corners")
	_check(lone < ways.corner_walks.size() * 0.1, "sidewalks meet at corners")


func _watch(layer, steps: int, label: String) -> Dictionary:
	for _settle in range(600):
		layer.advance(0.1)
	var seen: Dictionary = layer.core.PeopleChecked(steps, 0.1)
	var hit: Dictionary = seen.hit
	var bumped: Dictionary = seen.bumped
	print("With %s: %.0f walking, %.1f cycling, %.0f cars (%.0f%% standing); %d crossings, %d against the light, longest wait %.0f s; %d people hit %s, %d cyclists %s; frame median %.2f ms, p95 %.2f ms" % [label, seen.people, seen.bikes, seen.cars, seen.standing * 100.0, seen.crossed, seen.against, seen.slowest, hit.size(), hit.values().slice(0, 6), bumped.size(), bumped.values().slice(0, 6), seen.median_usec / 1000.0, seen.p95_usec / 1000.0])
	# (One in a few thousand may step off as the light turns.)
	_check(seen.against <= seen.crossed / 2000, "nobody crosses against the light (%d of %d)" % [seen.against, seen.crossed])
	_check(hit.is_empty(), "no car drives into anyone")
	_check(bumped.is_empty(), "no car drives into a cyclist")
	return seen


func _sum(values: PackedFloat32Array) -> float:
	var result := 0.0
	for value in values:
		result += value
	return result


func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)
		print("FAIL: ", message)
