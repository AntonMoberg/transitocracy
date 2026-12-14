extends SceneTree
## Animated cars: lanes connect, turns keep every street's flow, the number of
## cars on the streets is the simulation's, and queues stand and spill back.

const TestWorld = preload("res://tests/test_world.gd")
const Traffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const Layer = preload("res://scripts/ui/traffic_layer.gd")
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
	var lanes = Lanes.build(Lanes.collect(region, city, bounds.grow(0.5)), region.cities[city].center_km)
	print("Lanes: %d ways, %d junctions in %d ms" % [lanes.way_from.size(), lanes.node_points.size(), Time.get_ticks_msec() - started])
	_check_lanes(lanes)

	var boost := [1.0]
	var layer = Layer.new()
	layer.rng.seed = 7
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
	_check_queue(layer, lanes, region)
	# The same streets built again (a road opened elsewhere) keep their cars.
	var before: int = layer.count
	layer.set_lanes(Lanes.build(Lanes.collect(region, city, bounds.grow(0.5)), region.cities[city].center_km))
	layer.advance(0.0)
	print("Rebuilt streets: %d cars before, %d after" % [before, layer.count])
	_check(layer.count > before * 0.75 and layer.count < before * 1.15, "new streets elsewhere leave the cars where they are")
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
	var slow_before: int = _standing(layer)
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
	var standing: int = _standing(layer) - slow_before
	print("Queue of 150: %.0f placed on streets, %d more cars standing or crawling, %d on the road itself (room for %.0f)" % [queued, standing, layer.way_count[busiest], layer._storage(busiest)])
	_check(queued > 130.0, "a long queue spills into the streets behind")
	_check(standing > 80 and standing < 220, "the queue's cars stand in line")
	_check_spacing(layer)


func _standing(layer) -> int:
	var result := 0
	for track in layer.active:
		for id in track.cars:
			if layer.car_speed[id] < 2.0:
				result += 1
	return result


func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)
		print("FAIL: ", message)
