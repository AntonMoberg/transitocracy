extends RefCounted
## Splits a day's trips by mode for each origin neighborhood, with commute times and
## riders per transit line. Area summaries, daily fares and line previews share it
## so the preview predicts exactly what the day will record.

const ModeChoice = preload("res://scripts/simulation/mode_choice.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")

const UNREACHABLE_MINUTES = 100000.0
const SAME_PLACE_KM = 0.6 # trips inside one neighborhood


## Returns {"by_mode": [car, transit, active] PackedFloat32Array per neighborhood,
## "work_trips", "work_minutes": per neighborhood, "line_riders": {line id: daily riders}}.
## city_ids limits the work to trips starting in those cities (empty = everywhere).
## focus (neighborhood id -> true) also totals trips with both ends inside it as
## "focus_modes" (car, transit, active): the trips a line can actually carry.
## trace_line_id also returns "trace": {Vector2i(origin, destination): riders}
## for that line ("who rides it").
static func daily(region, flow_profile, service = null, city_ids: Array = [], focus: Dictionary = {}, trace_line_id: int = -1) -> Dictionary:
	if service == null:
		service = TransitNetwork.service(region)
	var count: int = region.neighborhoods.size()
	var by_mode: Array[PackedFloat32Array] = []
	for _mode in range(3):
		var values := PackedFloat32Array()
		values.resize(count)
		by_mode.append(values)
	var work_trips := PackedFloat32Array()
	work_trips.resize(count)
	var work_minutes := PackedFloat32Array()
	work_minutes.resize(count)
	var result := {"by_mode": by_mode, "work_trips": work_trips, "work_minutes": work_minutes, "line_riders": {}, "focus": focus, "focus_modes": Vector3.ZERO, "trace_line": trace_line_id, "trace": {}}
	if flow_profile == null:
		return result
	var cities: Dictionary = {}
	for city_id in city_ids:
		cities[city_id] = true
	_detailed(region, flow_profile, service, cities, result)
	return result


static func _detailed(region, flow_profile, service, cities: Dictionary, result: Dictionary) -> void:
	var count: int = region.neighborhoods.size()
	var fees: PackedFloat32Array = ModeChoice.parking_fees_by_neighborhood(region)
	var weekend: bool = flow_profile.active_weekend
	var shopping: Array = flow_profile.weekend_shopping_od if weekend else flow_profile.weekday_shopping_od
	var social: Array = flow_profile.weekend_social_od if weekend else flow_profile.weekday_social_od
	var work: Array = flow_profile.daily_work_od
	for origin in range(mini(count, work.size())):
		if not cities.is_empty() and not cities.has(region.neighborhoods[origin].city_id):
			continue
		var origin_position: Vector2 = region.neighborhoods[origin].position_km
		var times: PackedFloat32Array = region.travel_times[origin] if origin < region.travel_times.size() else PackedFloat32Array()
		var work_row: PackedFloat32Array = work[origin]
		var shopping_row: PackedFloat32Array = shopping[origin] if origin < shopping.size() else PackedFloat32Array()
		var social_row: PackedFloat32Array = social[origin] if origin < social.size() else PackedFloat32Array()
		for destination in range(mini(count, work_row.size())):
			var work_count: float = work_row[destination]
			var other: float = (shopping_row[destination] if destination < shopping_row.size() else 0.0) + (social_row[destination] if destination < social_row.size() else 0.0)
			if work_count + other <= 0.0:
				continue
			var distance: float = maxf(SAME_PLACE_KM, origin_position.distance_to(region.neighborhoods[destination].position_km))
			var car_minutes: float = times[destination] if destination < times.size() and times[destination] < UNREACHABLE_MINUTES and origin != destination else -1.0
			_add(result, service, origin, origin, destination, work_count, other, distance, fees[destination], car_minutes)


static func _add(result: Dictionary, service, record_at: int, origin: int, destination: int, work_count: float, other: float, distance: float, parking_fee: float, car_minutes: float) -> void:
	var line_option: Vector2 = service.best(origin, destination) if not service.is_empty() else Vector2(INF, -1)
	# Choices use the same inputs as road demand; network car times only feed the
	# reported commute minutes.
	var split: Vector3 = ModeChoice.shares(distance, parking_fee, 1.0, -1.0, line_option.x)
	var minutes: Vector3 = ModeChoice.mode_minutes(distance, car_minutes)
	var line_id := -1
	if line_option.y >= 0 and line_option.x < minutes.y:
		minutes.y = line_option.x
		line_id = int(service.lines[int(line_option.y)].id)
	_record(result, record_at, work_count + other, work_count, split, minutes, line_id)
	if line_id >= 0 and line_id == result.trace_line:
		var pair := Vector2i(origin, destination)
		result.trace[pair] = float(result.trace.get(pair, 0.0)) + (work_count + other) * split.y
	if not result.focus.is_empty() and result.focus.has(origin) and result.focus.has(destination) and origin != destination:
		result.focus_modes += split * (work_count + other)


static func _record(result: Dictionary, neighborhood_id: int, total: float, work_count: float, split: Vector3, minutes: Vector3, line_id: int) -> void:
	result.by_mode[ModeChoice.CAR][neighborhood_id] += total * split.x
	result.by_mode[ModeChoice.TRANSIT][neighborhood_id] += total * split.y
	result.by_mode[ModeChoice.ACTIVE][neighborhood_id] += total * split.z
	if line_id >= 0:
		result.line_riders[line_id] = float(result.line_riders.get(line_id, 0.0)) + total * split.y
	if work_count > 0.0:
		var experienced: float = split.x * minutes.x + split.z * minutes.z
		if is_finite(minutes.y):
			experienced += split.y * minutes.y
		result.work_trips[neighborhood_id] += work_count
		result.work_minutes[neighborhood_id] += work_count * experienced


## Totals over the given cities' neighborhoods, for previews and line cards.
static func totals(region, choices: Dictionary, city_ids: Array) -> Dictionary:
	var ids: Array = []
	for city_id in city_ids:
		ids.append_array(region.cities[city_id]["neighborhood_ids"])
	return totals_for(choices, ids)


## Totals over trips starting in the given neighborhoods.
static func totals_for(choices: Dictionary, neighborhood_ids: Array) -> Dictionary:
	var modes := Vector3.ZERO
	var work := 0.0
	var minutes := 0.0
	for neighborhood_id in neighborhood_ids:
		modes += Vector3(choices.by_mode[0][neighborhood_id], choices.by_mode[1][neighborhood_id], choices.by_mode[2][neighborhood_id])
		work += choices.work_trips[neighborhood_id]
		minutes += choices.work_minutes[neighborhood_id]
	var trips: float = modes.x + modes.y + modes.z
	return {"car_trips": modes.x, "transit_trips": modes.y, "active_trips": modes.z, "trips": trips,
		"car_share": modes.x / trips if trips > 0.0 else 0.0, "transit_share": modes.y / trips if trips > 0.0 else 0.0,
		"commute_minutes": minutes / work if work > 0.0 else 0.0}
