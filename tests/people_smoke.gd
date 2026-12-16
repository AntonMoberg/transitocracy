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
	layer.bikes.target *= 3.0
	_watch(layer, 6000, "a crowd")
	layer.show_people(false)
	_check(layer.people.count == 0 and layer.bikes.riders.is_empty(), "nobody is left once out of sight")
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
	var lanes = layer.lanes
	var people = layer.people
	for _settle in range(600):
		layer.advance(0.1)
	var sums := Vector4.ZERO
	var hit: Dictionary = {}
	var bumped: Dictionary = {}
	var against := 0
	var crossed := 0
	var on_road: Dictionary = {}
	var slowest := 0.0
	var waits := 0.0
	var spent: Array = []
	for step in range(steps):
		layer.advance(0.1)
		spent.append(layer.last_step_usec)
		sums += Vector4(people.count, layer.bikes.riders.size(), layer.count, 1.0)
		var on_now: Dictionary = {}
		for id in range(people.place.size()):
			var walk = people.place[id]
			if walk == null:
				continue
			slowest = maxf(slowest, people.waited[id])
			if walk.node < 0:
				continue
			on_now[id] = true
			if not on_road.has(id):
				crossed += 1
				for way in walk.ways_in:
					if lanes.way_control[way] == Lanes.LIGHT and lanes.light(way, layer.now) != 0:
						against += 1
		on_road = on_now
		for track in layer.active:
			for car in track.cars:
				waits += 0.1 if layer.car_speed[car] < 0.3 and layer.car_ride[car] < 0 else 0.0
		if step % 2 == 1:
			continue
		# Anyone on a crosswalk under a car, bus or tram?
		for walk in people.ways.walks:
			if walk.node < 0 or walk.people.is_empty():
				continue
			var near: Array = []
			for curve in lanes.node_curves[walk.node]:
				near.append(curve)
			for way in walk.ways_in + walk.ways_out:
				near.append_array(lanes.way_tracks[way])
			for track in near:
				for car in track.cars:
					if layer.car_size[car] < 0.9:
						continue
					var at: Dictionary = Routes.sample(track.points, clampf(layer.car_s[car], 0.0, track.length))
					for id in walk.people:
						var away: Vector2 = Footways._at(walk.points, people.s[id]) - at.point
						if absf(away.dot(at.direction)) < 2.3 and absf(away.cross(at.direction)) < 1.0:
							hit["%d:%d" % [car, id]] = [snappedf(layer.car_speed[car], 0.1), "lane" if track.target == null else "curve", layer.car_go[car], walk.ways_in.has(track.way), snappedf(layer.car_s[car], 0.1), snappedf(track.length, 0.1), lanes.way_control[walk.ways_in[0]], layer.car_ride[car]]
		for rider in layer.bikes.riders:
			var on: Dictionary = Routes.sample(rider.track.points, clampf(layer.car_s[rider.id], 0.0, rider.track.length))
			var side := Vector2(-on.direction.y, on.direction.x)
			var bike: Vector2 = on.point + side * layer.bikes.EDGE_M
			if rider.track.target == null:
				continue
			for curve in lanes.node_curves[lanes.way_to[rider.track.source.way]]:
				for car in curve.cars:
					var at: Dictionary = Routes.sample(curve.points, clampf(layer.car_s[car], 0.0, curve.length))
					var away: Vector2 = bike - at.point
					if absf(away.dot(at.direction)) < 2.5 and absf(away.cross(at.direction)) < 1.0:
						bumped["%d:%d" % [car, rider.id]] = [snappedf(layer.car_speed[car], 0.1), snappedf(layer.car_speed[rider.id], 0.1), snappedf(curve.bend, 0.1), snappedf(rider.track.bend, 0.1), curve.source.way == rider.track.source.way]
	spent.sort()
	var result := {"people": sums.x / sums.w, "bikes": sums.y / sums.w, "standing": waits / maxf(1.0, sums.z * 0.1)}
	print("With %s: %.0f walking, %.1f cycling, %.0f cars (%.0f%% standing); %d crossings, %d against the light, longest wait %.0f s; %d people hit %s, %d cyclists %s; frame median %.2f ms, p95 %.2f ms" % [label, result.people, result.bikes, sums.z / sums.w, result.standing * 100.0, crossed, against, slowest, hit.size(), hit.values().slice(0, 6), bumped.size(), bumped.values().slice(0, 6), spent[spent.size() / 2] / 1000.0, spent[spent.size() * 19 / 20] / 1000.0])
	# (One in a few thousand may step off as the light turns.)
	_check(against <= crossed / 2000, "nobody crosses against the light (%d of %d)" % [against, crossed])
	_check(hit.is_empty(), "no car drives into anyone")
	_check(bumped.is_empty(), "no car drives into a cyclist")
	return result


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
