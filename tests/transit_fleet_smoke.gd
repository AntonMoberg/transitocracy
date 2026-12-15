extends SceneTree
## Buses and trams drive their lines among the cars: as many as the line runs,
## halting at every stop, at red lights and stop signs, without jumping or
## driving through anyone; and the timetable counts the same stops and waits.

const TestWorld = preload("res://tests/test_world.gd")
const Traffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const Layer = preload("res://scripts/ui/traffic_layer.gd")
const Fleet = preload("res://scripts/ui/transit_fleet.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const Times = preload("res://scripts/simulation/transit_times.gd")
const Routes = preload("res://scripts/simulation/transit_routes.gd")
const LineSmoke = preload("res://tests/transit_line_smoke.gd")
var failures := 0


func _initialize() -> void:
	var setup: Dictionary = TestWorld.build(1729)
	var region = setup.region
	region.dev_mode = true
	var city: int = region.start_city_id
	var origin: Vector2 = region.cities[city].center_km
	var state = Traffic.new_day(region, setup.flow, setup.traffic_state.day_key * 86400)
	Traffic.set_focus(state, city)
	Traffic.advance(region, setup.flow, state, state.day_key * 86400 + 17 * 3600 + 1800, Traffic.MINUTE)
	var bounds := Rect2(origin, Vector2.ZERO)
	for id in region.cities[city].neighborhood_ids:
		if region.neighborhoods[id].street_layout != null:
			bounds = bounds.merge(region.neighborhoods[id].street_layout.bounds)

	# A bus back and forth, a tram back and forth, and loops of each that turn back.
	_add(region, TransitNetwork.BUS, LineSmoke.stop_points_across(region, city, 6), city, false)
	_add(region, TransitNetwork.TRAM, LineSmoke.stop_points_across(region, city, 5, TransitNetwork.TRAM), city, false)
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	for mode in [TransitNetwork.BUS, TransitNetwork.TRAM, TransitNetwork.BUS, TransitNetwork.TRAM]:
		var points: Array = []
		while points.size() < 4:
			var place: Dictionary = TransitNetwork.snap_stop(region, bounds.position + bounds.size * Vector2(rng.randf_range(0.2, 0.8), rng.randf_range(0.2, 0.8)), city, mode)
			if not place.is_empty():
				points.append(place.point)
		_add(region, mode, points, city, true)
	_check(region.transit_lines.size() >= 5, "the test lines are built (%d)" % region.transit_lines.size())
	_check_times(region)

	var lanes = Lanes.build(Lanes.collect(region, city, bounds.grow(0.5)), origin, Junctions.busy_cells(region, region.cities[city].neighborhood_ids))
	var layer = Layer.new()
	layer.rng.seed = 11
	layer.pace = 1.0 # street seconds, as the timetable
	layer.region = region
	layer.local_districts = state.local_districts
	var boost := 1.0 # as many cars as at the evening peak
	layer.road_sample = func(index: int, _link) -> Vector4:
		var served: Vector2 = state.last_served[index] * boost
		return Vector4(served.x, served.y, state.queues[index].x, state.queues[index].y)
	layer.set_lanes(lanes)
	layer.fleet.sync(region, city, origin, 17.5)
	_check(layer.fleet.plans.size() == region.transit_lines.size(), "every line finds its lanes (%d of %d)" % [layer.fleet.plans.size(), region.transit_lines.size()])
	layer.advance(0.0)
	var due := 0.0 # halts in a quarter of an hour by the timetable
	for line in region.transit_lines:
		due += TransitNetwork.vehicles(line, region) * 15.0 / Times.round_minutes(region, line) * line.stop_points.size() * (1 if line.loop else 2)
	_check_drive(layer, lanes, due)

	# The streets built anew (somewhere else in town): they drive on from where they are.
	var before: Dictionary = {}
	for ride in layer.fleet.rides.values():
		if ride.id >= 0:
			before[ride.number] = layer.fleet.place(ride, 0.0)
	layer.set_lanes(Lanes.build(Lanes.collect(region, city, bounds.grow(0.5)), origin, Junctions.busy_cells(region, region.cities[city].neighborhood_ids)))
	layer.fleet.sync(region, city, origin, 17.5)
	layer.advance(0.0)
	var moved := 0
	for number in before:
		var ride = layer.fleet.rides.get(number)
		if ride == null or ride.id < 0 or layer.fleet.place(ride, 0.0).distance_to(before[number]) > 30.0:
			moved += 1
	print("New streets: %d of %d vehicles not where they were" % [moved, before.size()])
	_check(moved <= before.size() * 0.2, "vehicles stay where they are when streets are added")

	# After hours they go home.
	layer.fleet.sync(region, city, origin, 2.0)
	for _step in range(9000):
		layer.advance(0.1)
	_check(layer.fleet.rides.is_empty(), "nothing runs at two in the morning (%d left)" % layer.fleet.rides.size())
	layer.fleet.sync(region, city, origin, 6.0)
	for _step in range(300):
		layer.advance(0.1)
	_check(layer.fleet.rides.size() > 0, "lines start in the morning")
	layer.free()
	print("Buses and trams: %s" % ("PASS" if failures == 0 else "%d FAILED" % failures))
	quit(failures)


func _add(region, mode: String, points: Array, city: int, loop: bool) -> void:
	var ids: Array = []
	var places: Array = []
	for point in points:
		var stop: Dictionary = TransitNetwork.add_stop(region, mode, TransitNetwork.snap_stop(region, point, city, mode))
		ids.append(int(stop.id))
		places.append(stop.point)
	var plan: Dictionary = TransitNetwork.plan_line(region, mode, places, loop, 4.0, [], ids)
	if plan.ok:
		TransitNetwork.add_line(region, plan.line, 0)


## Stops and junctions slow a line; lights on its way show in its timetable.
func _check_times(region) -> void:
	for line in region.transit_lines:
		var times: Dictionary = Times.of(region, line)
		var speed: float = TransitNetwork.line_speed(region, line)
		print("%s (%s): %.2f km, %d stops, %.1f min driving + %.1f standing a round, %.1f km/h, %d vehicles" % [line.name, "loop" if line.loop else "back and forth", line.length_km, line.stop_points.size(), times.drive, times.still, speed, TransitNetwork.vehicles(line, region)])
		_check(times.matched, "%s follows the streets" % line.name)
		_check(speed > 9.0 and speed < 26.0, "%s runs at a street line's speed (%.1f)" % [line.name, speed])
	var line: Dictionary = region.transit_lines[0]
	var quick: float = TransitNetwork.line_speed(region, line)
	var ride: float = Times.ride(Times.of(region, line), 1.0, false, 0, line.stop_points.size() - 1)
	var kept: Array = region.junction_controls
	var choices: Array = []
	for run in Routes.runs(line, region.cities[int(line.city_id)].center_km):
		var lanes = load("res://scripts/simulation/junction_delays.gd").survey(region).cities[int(line.city_id)][2]
		for step in Routes.follow(lanes, run):
			choices.append({"point": region.cities[int(line.city_id)].center_km + lanes.node_points[lanes.way_to[step.way]] * 0.001, "control": Junctions.SIGNALS, "main": Vector2.ZERO})
	Junctions.restore(region, choices)
	var slow: float = TransitNetwork.line_speed(region, line)
	var longer: float = Times.ride(Times.of(region, line), 1.0, false, 0, line.stop_points.size() - 1)
	print("Lights at every junction of %s: %.1f -> %.1f km/h, end to end %.1f -> %.1f min" % [line.name, quick, slow, ride, longer])
	_check(slow < quick and longer > ride, "lights on its way slow a bus line")
	Junctions.restore(region, kept)


func _check_drive(layer, lanes, due: float) -> void:
	var fleet = layer.fleet
	var wanted := 0
	for plan in fleet.plans.values():
		wanted += plan.count
	var last: Dictionary = {}
	var rounds: Dictionary = {}
	var halts := 0
	var jumps: Array = []
	var ran := 0
	var rolled := 0
	var met := 0
	var overlaps := 0
	var touches: Dictionary = {} # car and vehicle -> tenths of a second, and how
	var shown := 0
	var standing: Dictionary = {}
	var longest := 0.0
	var spent: Array = []
	for step in range(9000): # fifteen minutes
		var before: Dictionary = {}
		for ride in fleet.rides.values():
			if ride.id >= 0:
				before[ride.number] = [ride.id, layer.car_track[ride.id], layer.car_go[ride.id], layer.car_halted[ride.id], ride.stop, ride.step, layer.car_s[ride.id]]
		layer.advance(0.1)
		spent.append(layer.last_step_usec)
		for ride in fleet.rides.values():
			if ride.id < 0:
				last.erase(ride.number)
				continue
			shown += 1
			var front: Vector2 = fleet.place(ride, 0.0)
			var rear: Vector2 = fleet.place(ride, ride.plan.length)
			if last.has(ride.number) and before.has(ride.number):
				var was: Array = last[ride.number]
				# A tram that turns back swaps its ends.
				var jump: float = minf(maxf(front.distance_to(was[0]), rear.distance_to(was[1])), maxf(front.distance_to(was[1]), rear.distance_to(was[0])))
				if jump > 3.0:
					jumps.append([ride.plan.line_id, ride.plan.tram, snappedf(jump, 0.1), ride.step, before[ride.number][5], snappedf(before[ride.number][6], 0.1), snappedf(layer.car_s[ride.id], 0.1), layer.car_track[ride.id].target != null])
			last[ride.number] = [front, rear]
			var length: float = front.distance_to(rear)
			if length > ride.plan.length + 1.0:
				overlaps += 1
			standing[ride.number] = standing.get(ride.number, 0.0) + 0.1 if layer.car_speed[ride.id] < 0.3 else 0.0
			longest = maxf(longest, standing[ride.number])
			if not before.has(ride.number):
				continue
			var old: Array = before[ride.number]
			if ride.step == old[5] and ride.stop > old[4]:
				halts += 1
			if ride.step != old[5]:
				rounds[ride.number] = rounds.get(ride.number, 0) + 1
			if old[1].target == null and old[2] == 0 and layer.car_go[ride.id] == 1 and layer.car_track[ride.id] == old[1]:
				var control: int = lanes.way_control[old[1].way]
				if control == Lanes.LIGHT and lanes.light(old[1].way, layer.now) == 0:
					ran += 1
				if control in [Lanes.HALT, Lanes.HALT_ALL] and old[3] < 0.0:
					rolled += 1
		# Nobody inside a vehicle in its lane, and none across its path.
		for track in layer.active:
			for index in range(1, track.cars.size()):
				var ahead: int = track.cars[index - 1]
				if layer.car_ride[ahead] >= 0 and layer.car_size[ahead] > 0.95 and layer.car_size[track.cars[index]] > 0.95 and layer.car_leaving[track.cars[index]] == 0 and layer.car_s[ahead] - layer.car_tail[ahead] - 1.5 < layer.car_s[track.cars[index]]:
					overlaps += 1
		if step % 2 == 0:
			_touching(layer, touches)
		for node in range(lanes.node_curves.size()):
			var driven: Array = lanes.node_curves[node].filter(func(curve) -> bool: return not curve.cars.is_empty() or fleet.tail_on(curve) > 0.5)
			for a in range(driven.size()):
				for b in range(a + 1, driven.size()):
					if lanes.node_control[node] != Junctions.NONE and not driven[a].ramp and not driven[b].ramp and driven[a].source != driven[b].source and lanes.conflict(driven[a], driven[b]):
						met += 1
	spent.sort()
	var touched := 0
	var kinds: Dictionary = {}
	for value in touches.values():
		touched += value[0]
		kinds[value[1]] = kinds.get(value[1], 0) + value[0]
	print("Cars touching a bus or tram: %d pairs, %.1f s in all; %s" % [touches.size(), touched * 0.2, kinds])
	_check(touched * 0.2 < 8.0, "cars keep clear of buses and trams (all but a corner now and then)")
	var idle: Array = fleet.rides.values().filter(func(ride) -> bool: return rounds.get(ride.number, 0) < 5)
	print("%d vehicles run, %.1f on the street on average, %d halts in 15 min (%.0f by the timetable), longest stand %.0f s; jumps %d %s, red lights run %d, stops rolled %d, crossing paths %d, overlaps %d; %d hardly moved %s; frame median %.2f ms, p95 %.2f ms with %d cars" % [wanted, shown / 9000.0, halts, due, longest, jumps.size(), jumps.slice(0, 6), ran, rolled, met, overlaps, idle.size(), idle.map(func(ride) -> Array: return [ride.plan.line_id, ride.step, ride.id]), spent[4500] / 1000.0, spent[8550] / 1000.0, layer.count])
	_check(shown / 9000.0 > wanted * 0.8, "the line's vehicles are on the street")
	_check(halts > due * 0.7 and halts < due * 1.3, "they halt at their stops about as often as the timetable says")
	_check(jumps.is_empty(), "they never jump")
	_check(ran == 0 and rolled == 0, "they obey lights and stop signs")
	_check(met == 0, "their tails clear a junction before others cross")
	_check(overlaps == 0, "nobody drives into them")
	_check(idle.is_empty(), "none is stuck")


## Cars whose bodies overlap a bus's or tram's, as drawn; why, by where each was.
func _touching(layer, touches: Dictionary) -> void:
	var fleet = layer.fleet
	var cars: Array = []
	for track in layer.active:
		for id in track.cars:
			if layer.car_ride[id] < 0 and layer.car_size[id] > 0.95:
				var at: Dictionary = Routes.sample(track.points, clampf(layer.car_s[id], 0.0, track.length))
				cars.append([id, at.point, at.direction, track])
	for ride in fleet.rides.values():
		if ride.id < 0 or layer.car_size[ride.id] < 0.95:
			continue
		var sections: int = fleet.TRAM_SECTIONS if ride.plan.tram else 1
		var each: float = ride.plan.length / sections
		for index in range(sections):
			var front: Vector2 = fleet.place(ride, each * index)
			var rear: Vector2 = fleet.place(ride, each * (index + 1))
			var middle: Vector2 = (front + rear) * 0.5
			var along: Vector2 = (front - rear).normalized()
			for car in cars:
				if car[1].distance_to(middle) > each:
					continue
				if _overlap(middle, along, Vector2(each * 0.5, fleet.HALF_WIDTH), car[1], car[2], Vector2(2.05, 0.8)):
					var key := "%d:%d" % [car[0], ride.number]
					var track = car[3]
					var own = layer.car_track[ride.id]
					var kind: String = "%s %s, car %s %s" % ["tram" if ride.plan.tram else "bus", "turning" if own.target != null else ("turning back" if ride.plan.steps[ride.step].ending != fleet.GO else "in lane"), "turning" if track.target != null else "in lane", "moving" if layer.car_speed[car[0]] > 0.3 else "standing"]
					var entry: Array = touches.get(key, [0, kind])
					entry[0] += 1
					touches[key] = entry


static func _overlap(a: Vector2, a_along: Vector2, a_half: Vector2, b: Vector2, b_along: Vector2, b_half: Vector2) -> bool:
	var axes: Array = [a_along, Vector2(-a_along.y, a_along.x), b_along, Vector2(-b_along.y, b_along.x)]
	for axis in axes:
		var reach_a: float = a_half.x * absf(a_along.dot(axis)) + a_half.y * absf(a_along.cross(axis))
		var reach_b: float = b_half.x * absf(b_along.dot(axis)) + b_half.y * absf(b_along.cross(axis))
		if absf((b - a).dot(axis)) > reach_a + reach_b:
			return false
	return true


func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)
		print("FAIL: ", message)
