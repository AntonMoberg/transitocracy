extends SceneTree
## Parked cars stand in painted bays, one to a bay and off the travel lanes, in
## the numbers the simulation gives each district through the day.

const UiFixture = preload("res://tests/ui_fixture.gd")
const ParkedCars = preload("res://scripts/ui/parked_cars.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const TrafficLayer = preload("res://scripts/ui/traffic_layer.gd")
const TransitFleet = preload("res://scripts/ui/transit_fleet.gd")
const Lanes = preload("res://scripts/simulation/traffic_lanes.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1280, 800)
	var main = await UiFixture.attach_small(self)
	main.playing = false
	var region = main.region
	var city: int = region.start_city_id
	main._navigate_to(region.city_jurisdiction_ids[city])
	var view = main.city_view
	var deadline: int = Time.get_ticks_msec() + 90000
	while view._detail_source().is_empty() and Time.get_ticks_msec() < deadline:
		await process_frame
	var source: Dictionary = view._detail_source()
	_check(not source.is_empty() and source.parking_bays.size() > 1000, "streets have parking bays")

	var layer = ParkedCars.new()
	root.add_child(layer)
	layer.sync(region, city, source, view.origin_km)
	# Until laid out: first the districts' lots (on workers), then the bays.
	while (layer.thread != null or layer.streets_key == 0) and Time.get_ticks_msec() < deadline:
		await process_frame
		layer.sync(region, city, source, view.origin_km)
	var bays := 0
	var places: Dictionary = {}
	var close := 0
	for lot in layer.lots.values():
		bays += lot.multimesh.instance_count
		var buffer: PackedFloat32Array = lot.multimesh.buffer
		for index in range(0, buffer.size(), 16):
			var at := Vector2(buffer[index + 3], buffer[index + 11])
			var cell := Vector2i((at / 4.0).floor())
			for dx in range(-1, 2):
				for dy in range(-1, 2):
					for other in places.get(cell + Vector2i(dx, dy), []):
						if at.distance_to(other) < 2.0:
							close += 1
			if not places.has(cell):
				places[cell] = []
			places[cell].append(at)
	print("%d bays by buildings, %d overlapping" % [bays, close])
	_check(bays > 1000, "the town's bays are found")
	_check(close < bays * 0.01, "cars do not stand in each other (%d of %d)" % [close, bays])

	var state = main.traffic_state
	var was: int = state.unix_seconds
	var by_hour: Dictionary = {}
	var taken: Dictionary = {} # hour -> share of downtown's bays with a car
	var downtown: Array = region.cities[city].neighborhood_ids.slice(0, 4)
	for hour in [3, 11, 22]:
		state.unix_seconds = state.day_key * 86400 + hour * 3600
		layer.update(region, state, 400.0)
		by_hour[hour] = layer.parked.duplicate()
		var shown := 0
		var room := 0
		for id in downtown:
			if layer.lots.has(id):
				shown += layer.lots[id].multimesh.visible_instance_count
				room += layer.lots[id].multimesh.instance_count
		taken[hour] = float(shown) / maxf(1.0, room)
		print("%02d:00: %d cars at the kerb, downtown %.0f%% full" % [hour, layer.shown_total(), taken[hour] * 100.0])
	state.unix_seconds = was
	var people := 0.0
	var totals: Dictionary = {3: 0.0, 11: 0.0, 22: 0.0}
	var emptied := 0
	var filled := 0
	for id in layer.lots:
		people += region.neighborhoods[id].population
		for hour in totals:
			totals[hour] += by_hour[hour][id]
		var change: float = by_hour[11][id] - by_hour[3][id]
		emptied += 1 if change < -10.0 else 0
		filled += 1 if change > 10.0 else 0
	print("%d districts emptier at 11:00 than at night, %d fuller" % [emptied, filled])
	_check(absf(totals[3] - people * ParkedCars.CARS_PER_PERSON) < people * 0.02, "at night the town has its residents' cars")
	_check(absf(totals[11] - totals[3]) < totals[3] * 0.02, "trips within town move cars about, not in or out")
	_check(emptied > 0 and filled > 0, "cars move from homes to jobs in the morning")
	_check(taken[11] > 0.85 and taken[3] < 0.7 and taken[22] < 0.75, "downtown's kerbs fill by day and empty at night")
	await _check_corners(layer, region, city, source, view)
	layer.free()
	await _check_trips(main, view)
	print("Parked cars: %s" % ("PASS" if failures == 0 else "%d FAILED" % failures))
	quit(failures)


## Moving cars start from parked ones and park at the end of their trips.
func _check_trips(main, view) -> void:
	main.set_3d_view(true)
	view.set_top_down(false) # a tilted camera close in, as when watching the streets
	main.playing = true
	var deadline: int = Time.get_ticks_msec() + 90000
	while (view.cars_node == null or view.cars_node.parking == null) and Time.get_ticks_msec() < deadline:
		view.distance = 600.0
		view._update_camera()
		await process_frame
	_check(view.cars_node != null and view.cars_node.parking != null, "traffic finds the parked cars' places")
	if view.cars_node == null:
		return
	# Half a minute, then the clock on ten hours: some lots in sight now
	# have too many cars, others too few.
	for half in range(2):
		var until: int = Time.get_ticks_msec() + 20000
		while Time.get_ticks_msec() < until:
			view.distance = 600.0
			view._update_camera()
			await process_frame
		main.traffic_state.unix_seconds += 10 * 3600
	var ends: Dictionary = view.cars_node.trip_ends
	print("Faded in sight when stuck: %d" % ends.get("stuck", 0))
	print("Trips: out of bays/stalls/doors %s, into them %s; %d appeared, %d faded on the street; %d sent to park from out of sight, %d places no car can reach" % [ends.out, ends["in"], ends.appeared, ends.faded, ends.sent, ends.no_way])
	_check(ends.out[ParkedCars.BAY] + ends.out[ParkedCars.STALL] > 0, "cars pull out of kerbside bays and lots")
	_check(ends["in"].reduce(func(a, b): return a + b, 0) > 0, "cars park at the end of their trips")
	var placed: int = ends.out.reduce(func(a, b): return a + b, 0) + ends["in"].reduce(func(a, b): return a + b, 0)
	_check(placed > ends.appeared + ends.faded, "most trips start and end in places, not out of nothing")
	_check(ends.appeared == 0 and ends.faded <= 6, "no car pops in, and next to none fades, in sight (%d)" % ends.faded)
	_check(ends.sent > 0, "cars in sight come by road from out of it, not out of nothing")
	main.playing = false


## Nobody parks where buses and trams cut a corner.
func _check_corners(layer, region, city: int, source: Dictionary, view) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	var bounds := Rect2(region.cities[city].center_km, Vector2.ZERO)
	for id in region.cities[city].neighborhood_ids:
		if region.neighborhoods[id].street_layout != null:
			bounds = bounds.merge(region.neighborhoods[id].street_layout.bounds)
	var traffic = TrafficLayer.new()
	traffic.set_lanes(Lanes.build(Lanes.collect(region, city, bounds.grow(0.5)), view.origin_km, Junctions.busy_cells(region, region.cities[city].neighborhood_ids)))
	var fleet = traffic.fleet
	for number in range(6):
		var mode: String = [TransitNetwork.TRAM, TransitNetwork.BUS][number % 2]
		var points: Array = []
		while points.size() < 4:
			var place: Dictionary = TransitNetwork.snap_stop(region, bounds.position + bounds.size * Vector2(rng.randf_range(0.2, 0.8), rng.randf_range(0.2, 0.8)), city, mode)
			if not place.is_empty():
				points.append(place.point)
		var plan: Dictionary = TransitNetwork.plan_line(region, mode, points, true, 10.0)
		if plan.ok:
			var line: Dictionary = plan.line
			line["id"] = number
			fleet.plans[number] = fleet.make_plan(line, view.origin_km)
	var pieces: Array = TransitFleet.corners(fleet.paths(), 0.0)
	var hit_before: int = _hits(layer, pieces)
	layer.check_at = 0
	layer.sync(region, city, source, view.origin_km, fleet.paths())
	while layer.thread != null:
		await process_frame
		layer.sync(region, city, source, view.origin_km, fleet.paths())
	var hit: int = _hits(layer, pieces)
	print("%d lines turn: %d parked cars in their way before, %d now, %d bays closed" % [fleet.plans.size(), hit_before, hit, layer.no_parking.size()])
	_check(hit_before > 0 and hit == 0, "nobody parks where buses and trams turn")
	_check(layer.no_parking.size() < fleet.plans.size() * 60, "only the corners are closed")
	traffic.free()


func _hits(layer, pieces: Array) -> int:
	var result := 0
	for lot in layer.lots.values():
		var buffer: PackedFloat32Array = lot.multimesh.buffer
		for index in range(0, buffer.size(), 16):
			var at := Vector2(buffer[index + 3], buffer[index + 11])
			var car: PackedVector2Array = ParkedCars._rectangle(at, Vector2(buffer[index], buffer[index + 8]), Vector2(2.2, 0.9))
			if pieces.any(func(piece: PackedVector2Array) -> bool: return piece[0].distance_squared_to(at) < 400.0 and not Geometry2D.intersect_polygons(piece, car).is_empty()):
				result += 1
	return result


func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)
