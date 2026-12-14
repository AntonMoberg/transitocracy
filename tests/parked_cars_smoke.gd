extends SceneTree
## Parked cars stand in painted bays, one to a bay and off the travel lanes, in
## the numbers the simulation gives each district through the day.

const UiFixture = preload("res://tests/ui_fixture.gd")
const ParkedCars = preload("res://scripts/ui/parked_cars.gd")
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
	while layer.thread != null and Time.get_ticks_msec() < deadline:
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
	layer.free()
	print("Parked cars: %s" % ("PASS" if failures == 0 else "%d FAILED" % failures))
	quit(failures)


func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)
