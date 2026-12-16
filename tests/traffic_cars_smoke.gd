extends SceneTree
## Animated cars: lanes connect, turns keep every street's flow, the number of
## cars on the streets is the simulation's, and queues stand and spill back.

const TestWorld = preload("res://tests/test_world.gd")
const Traffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const Layer = preload("res://scripts/ui/traffic_layer.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
var failures := 0


func _initialize() -> void:
	var setup: Dictionary = TestWorld.build(1729)
	var region = setup.region
	var city: int = region.start_city_id
	var state = Traffic.new_day(region, setup.flow, setup.traffic_state.day_key * 86400)
	Traffic.set_focus(state, city)
	Traffic.advance(region, setup.flow, state, state.day_key * 86400 + 17 * 3600 + 1800, Traffic.MINUTE)
	var bounds := Rect2(region.cities[city].center_km, Vector2.ZERO)
	for id in region.cities[city].neighborhood_ids:
		if region.neighborhoods[id].street_layout != null:
			bounds = bounds.merge(region.neighborhoods[id].street_layout.bounds)
	var started: int = Time.get_ticks_msec()
	var lanes = Lanes.build(Lanes.collect(region, city, bounds.grow(0.5)), region.cities[city].center_km, Junctions.busy_cells(region, region.cities[city].neighborhood_ids))
	print("Lanes: %d ways, %d junctions in %d ms" % [lanes.way_from.size(), lanes.node_points.size(), Time.get_ticks_msec() - started])
	_check_lanes(lanes)
	_check_controls(lanes)
	_check_agreement(lanes, region, city)

	var boost := [1.0]
	var layer = Layer.new()
	layer.rng.seed = 7
	layer.pace = 1.0 # the checks count street seconds
	layer.region = region
	layer.local_districts = state.local_districts
	layer.road_sample = func(index: int, _link) -> Vector4:
		var served: Vector2 = state.last_served[index] * boost[0]
		return Vector4(served.x, served.y, state.queues[index].x, state.queues[index].y)
	layer.set_lanes(lanes)
	layer.advance(0.0)
	_check_turns(lanes, layer.flow)
	_run_counts(layer, "true flow")
	_check(layer.expected_total() > 35.0, "a town of 17,000 has dozens of cars driving at rush hour (%.0f)" % layer.expected_total())
	# Enough traffic for the averages to mean something.
	boost[0] = 4.0
	_run_counts(layer, "4x flow")
	_check_driving(layer, lanes, "by the rules", 0.02)
	# Whatever the player makes of the junctions, cars cope.
	var choices: Array = []
	for node in range(lanes.node_points.size()):
		var direction: Vector2 = lanes.side_direction(node) if node % 2 == 0 else Vector2.ZERO
		choices.append({"point": region.cities[city].center_km + lanes.node_points[node] * 0.001, "control": Junctions.CHOICES[layer.rng.randi() % Junctions.CHOICES.size()], "main": direction})
	lanes.apply_choices(choices, region.cities[city].center_km)
	for _step in range(200):
		layer.advance(0.1) # those already on their way past an old sign
	_check_driving(layer, lanes, "random controls", 0.05)
	lanes.apply_choices([], region.cities[city].center_km)
	for _step in range(1800):
		layer.advance(0.1)
	_check_queue(layer, lanes, region)
	# The same streets built again (a road opened elsewhere) keep their cars.
	var before: int = layer.count
	layer.set_lanes(Lanes.build(Lanes.collect(region, city, bounds.grow(0.5)), region.cities[city].center_km, Junctions.busy_cells(region, region.cities[city].neighborhood_ids)))
	layer.advance(0.0)
	print("Rebuilt streets: %d cars before, %d after" % [before, layer.count])
	_check(layer.count > before * 0.75 and layer.count < before * 1.15, "new streets elsewhere leave the cars where they are")
	_check_spacing(layer)
	var clock: float = layer.now
	layer.pace = Layer.PACE
	for _step in range(100):
		layer.advance(0.05)
	_check(absf(layer.now - clock - 5.0 * Layer.PACE) < 0.01, "the streets run at their own pace")
	_check_spacing(layer)
	layer.free()
	print("Animated cars: %s" % ("PASS" if failures == 0 else "%d FAILED" % failures))
	quit(failures)


func _check_lanes(lanes) -> void:
	var local_joined := 0
	var local_ends := 0
	for way in range(lanes.way_from.size()):
		for track in lanes.way_tracks[way]:
			if track.points.size() < 2 or track.length <= 0.0:
				_check(false, "way %d has a lane of no length" % way)
		if lanes.node_out[lanes.way_to[way]].is_empty():
			_check(false, "way %d has no way out" % way)
		if lanes.way_class[way] == "Local":
			local_ends += 1
			if lanes.node_out[lanes.way_to[way]].size() > 1:
				local_joined += 1
	print("Local street ends joined to another street: %d of %d" % [local_joined, local_ends])
	_check(local_joined > local_ends * 0.85, "side streets join the streets they meet")


## Every junction has a sensible control: the bigger road never gives way to a
## smaller one, and lights are few.
func _check_controls(lanes) -> void:
	var counts: Dictionary = {}
	var lights: Array = []
	for node in range(lanes.node_points.size()):
		var control: String = lanes.node_control[node]
		counts[control] = counts.get(control, 0) + 1
		if control == Junctions.SIGNALS:
			lights.append(lanes.node_points[node].round())
		var free := -1
		var waiting := -1
		for way in lanes.node_in[node]:
			var rank: int = Junctions.RANK[lanes.way_class[way]]
			if lanes.way_control[way] == Lanes.FREE:
				free = maxi(free, rank)
			elif lanes.way_control[way] in [Lanes.HALT, Lanes.GIVE_WAY]:
				waiting = maxi(waiting, rank)
		_check(free < 0 or waiting <= free, "a bigger road gives way to a smaller one at junction %d" % node)
		_check(lanes.node_in[node].size() != 3 or control != Junctions.NONE or lanes._arms(node).size() < 3 or lanes.node_in[node].any(func(way: int) -> bool: return lanes.way_class[way] == "Highway"), "junction %d has no control" % node)
	print("Controls: %s; lights at %s" % [counts, lights])
	_check(counts.get(Junctions.SIGNALS, 0) >= 3 and counts.get(Junctions.SIGNALS, 0) < 40, "a small town has some traffic lights, not one on every corner")
	for control in [Junctions.STOP, Junctions.ALL_STOP, Junctions.YIELD]:
		_check(counts.get(control, 0) > 0, "some junctions are: %s" % control)
	for way in range(lanes.way_from.size()):
		if lanes.way_control[way] == Lanes.LIGHT:
			var both := false
			for other in lanes.node_in[lanes.way_to[way]]:
				for step in range(72):
					both = both or (lanes.way_phase[other] != lanes.way_phase[way] and lanes.light(way, step * 0.5) > 0 and lanes.light(other, step * 0.5) > 0)
			_check(not both, "crossing roads never have green together")


## The simulation slows junctions down by the same controls the streets show.
func _check_agreement(lanes, region, city: int) -> void:
	var controls: PackedStringArray = Junctions.all(region)
	var compared := 0
	var odd: Array = []
	for index in range(region.road_nodes.size()):
		if controls[index] in [Junctions.NONE, Junctions.INTERCHANGE]:
			continue
		var at: Vector2 = (region.road_nodes[index].position_km - region.cities[city].center_km) * 1000.0
		for node in range(lanes.node_points.size()):
			if lanes.node_points[node].distance_to(at) < 2.5:
				compared += 1
				if lanes.node_control[node] != controls[index]:
					odd.append([at.round(), controls[index], lanes.node_control[node]])
	print("Simulated and shown controls: %d junctions, %d differ %s" % [compared, odd.size(), odd.slice(0, 6)])
	_check(compared > 10 and odd.size() <= compared * 0.15, "the simulation and the streets agree on the controls")


## In heavy traffic: nobody runs a red light or a stop sign, and paths that
## cross are never driven together.
func _check_driving(layer, lanes, label: String, patience: float) -> void:
	var entered := 0
	var ran := 0
	var rolled := 0
	var met := 0
	var gave_up := 0
	var held := 0.0 # seconds cars going straight on stand at a green light with room beyond
	var straight := 0
	var spent: Array = []
	for _step in range(6000): # ten minutes
		var before: Dictionary = {}
		for id in range(layer.car_track.size()):
			var track = layer.car_track[id]
			if track != null and track.target == null and track.length - layer.car_s[id] < 25.0:
				before[id] = [track, layer.car_go[id], layer.car_halted[id], layer.car_s[id]]
			if track != null and layer.car_wait[id] > 60.0 and layer.car_size[id] >= 1.0:
				gave_up += 1
		layer.advance(0.1)
		spent.append(layer.last_step_usec)
		for id in before:
			var from = before[id][0]
			if lanes.way_control[from.way] == Lanes.LIGHT and layer.car_track[id] == from and layer.car_next[id] != null:
				var line: float = from.length - lanes.way_stop[from.way] + 0.3
				var light: int = lanes.light(from.way, layer.now)
				var on: bool = absf(layer.car_next[id].bend) < 0.6
				if before[id][3] <= line and layer.car_s[id] > line:
					if light == 0:
						ran += 1
						print("On red: bend %.1f, %.1f m/s, had the go-ahead %s, waited %.1f s" % [layer.car_next[id].bend, layer.car_speed[id], before[id][1], layer.car_wait[id]])
					straight += 1 if on else 0
				elif on and light == 2 and lanes.light(from.way, layer.now - 2.5) == 2 and from.cars[0] == id and layer.car_speed[id] < 0.2 and line - layer.car_s[id] < 2.3 and layer._may_enter(id, from, layer.car_next[id], 0.0) != Layer.FULL:
					held += 0.1
			if before[id][1] == 0 and layer.car_go[id] == 1 and layer.car_track[id] == from:
				entered += 1
				var control: int = lanes.way_control[from.way]
				if control == Lanes.LIGHT and lanes.light(from.way, layer.now) == 0:
					ran += 1
				if control in [Lanes.HALT, Lanes.HALT_ALL] and before[id][2] < 0.0:
					rolled += 1
		for node in range(lanes.node_curves.size()):
			var driven: Array = lanes.node_curves[node].filter(func(curve) -> bool: return not curve.cars.is_empty() and not curve.ramp)
			for a in range(driven.size()):
				for b in range(a + 1, driven.size()):
					if lanes.node_control[node] != Junctions.NONE and driven[a].source != driven[b].source and lanes.conflict(driven[a], driven[b]):
						met += 1
	spent.sort()
	print("Junctions, %s: %d cars went in, %d ran a red light, %d rolled a stop sign, %d tenths of a second with crossing paths in use, %d gave up waiting; frames: median %.2f ms, p95 %.2f ms with %d cars" % [label, entered, ran, rolled, met, gave_up, spent[spent.size() / 2] / 1000.0, spent[spent.size() * 19 / 20] / 1000.0, layer.count])
	_check(entered > 500, "cars get through the junctions")
	print("Going straight on at lights: %d cars, %.0f s held up on green" % [straight, held])
	# (One may turn into a very short street too late to stop for its light.)
	_check(ran <= entered * 0.0002, "nobody runs a red light")
	# (Most of it is fair: giving way to oncoming turns and to traffic still
	# clearing the junction, and queues backing up from short streets.)
	_check(held < straight * 2.0, "green means go (%.1f s a car)" % (held / maxf(1.0, straight)))
	_check(rolled == 0, "nobody rolls through a stop sign")
	_check(met == 0, "cars on crossing paths take turns")
	_check(gave_up < entered * patience, "hardly anyone waits for over a minute")


func _check_turns(lanes, flow: PackedFloat32Array) -> void:
	var worst := 0.0
	var off := 0.0
	var total := 0.0
	for node in range(lanes.node_points.size()):
		var rows: Array = lanes.turns(node, flow)
		for column in range(lanes.node_out[node].size()):
			var sum := 0.0
			for row in rows:
				sum += row[column]
			var wanted: float = flow[lanes.node_out[node][column]]
			off += absf(sum - wanted)
			total += wanted
			worst = maxf(worst, absf(sum - wanted))
	print("Turns: %.2f%% of flow misplaced, worst %.2f cars/h" % [100.0 * off / total, worst])
	_check(total > 0.0 and off / total < 0.02, "turn shares keep each street's flow")


func _run_counts(layer, label: String) -> void:
	layer.refresh_wait = 0.0
	for _step in range(3000): # settle: 5 minutes
		layer.advance(0.1)
	var sum := 0.0
	var samples := 0
	var slowest := 0
	for step in range(6000):
		layer.advance(0.1)
		slowest = maxi(slowest, layer.last_step_usec)
		if step % 10 == 0:
			sum += layer.count
			samples += 1
	var wanted: float = layer.expected_total()
	print("%s: %.1f cars on average, %.1f simulated, slowest frame %.2f ms" % [label, sum / samples, wanted, slowest / 1000.0])
	_check(absf(sum / samples - wanted) < maxf(4.0, wanted * 0.25), "%s: as many cars as simulated" % label)
	_check_spacing(layer)


func _check_spacing(layer) -> void:
	var listed := 0
	for track in layer.active:
		listed += track.cars.size()
		for index in range(1, track.cars.size()):
			if layer.car_s[track.cars[index]] > layer.car_s[track.cars[index - 1]]:
				_check(false, "cars in a lane keep their order")
	_check(listed == layer.count, "every car is in one lane (%d of %d)" % [listed, layer.count])


## A queue longer than its road: cars stand at its end and on into the streets behind.
func _check_queue(layer, lanes, region) -> void:
	var busiest := -1
	for way in range(lanes.way_from.size()):
		if lanes.sources[lanes.way_source[way]][0] == 0 and layer._storage(way) < 60.0 and layer.flow[way] > 0.0 and (busiest < 0 or layer.flow[way] > layer.flow[busiest]):
			busiest = way
	var source: Array = lanes.sources[lanes.way_source[busiest]]
	var before: Callable = layer.road_sample
	layer.road_sample = func(index: int, link) -> Vector4:
		var sample: Vector4 = before.call(index, link)
		if index == source[1]:
			sample[2 + busiest % 2] = 150.0
		return sample
	for _step in range(1200):
		layer.advance(0.1)
	var queued := 0.0
	for way in range(lanes.way_from.size()):
		queued += layer.queue[way]
	var standing: int = _standing(layer)
	print("Queue of 150: %.0f placed on streets, %d cars standing on them, %d on the road itself (room for %.0f)" % [queued, standing, layer.way_count[busiest], layer._storage(busiest)])
	_check(queued > 130.0, "a long queue spills into the streets behind")
	_check(standing > 110 and standing < 200, "the queue's cars stand in line")
	_check_spacing(layer)


## Cars standing on the streets with a queue, on average over two light cycles.
func _standing(layer) -> int:
	var result := 0
	for _step in range(720):
		layer.advance(0.1)
		for track in layer.active:
			if track.target != null or layer.queue[track.way] < 0.5:
				continue
			for id in track.cars:
				if layer.car_speed[id] < 2.0:
					result += 1
	return roundi(result / 720.0)


func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)
		print("FAIL: ", message)
