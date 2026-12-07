extends RefCounted
## Daily key figures for every jurisdiction, with a rolling history for sparklines.
##
## Figures come from the current region, its daily trip flows (split by ModeChoice)
## and the traffic profile. Neighborhood figures roll up to every containing area,
## so a city, county, region and the state always agree with their parts.

const ModeChoice = preload("res://scripts/simulation/mode_choice.gd")
const FlowProfile = preload("res://scripts/simulation/flow_profile.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")

const HISTORY_DAYS = 30
const PEAK_HOURS = [7, 8, 16, 17]
const UNREACHABLE_MINUTES = 100000.0
const KEYS = ["population", "jobs", "households", "car_share", "transit_share", "active_share", "commute_minutes", "peak_road_use"]

var last_day_key: int = -1
## jurisdiction id -> latest figures (Dictionary keyed by KEYS)
var latest: Dictionary = {}
## jurisdiction id -> {key: PackedFloat32Array}, oldest first
var history: Dictionary = {}


func clear() -> void:
	last_day_key = -1
	latest.clear()
	history.clear()


func record(region, flow_profile, traffic_profile, day_key: int) -> void:
	last_day_key = day_key
	var trips: Dictionary = _trip_accumulators(region, flow_profile)
	var roads: Dictionary = _road_use_by_city(region, traffic_profile)
	for area in region.jurisdictions:
		var figures: Dictionary = _area_figures(region, area, trips, roads)
		latest[area.id] = figures
		var series: Dictionary = history.get(area.id, {})
		for key in KEYS:
			var values: PackedFloat32Array = series.get(key, PackedFloat32Array())
			values.append(float(figures[key]))
			if values.size() > HISTORY_DAYS:
				values = values.slice(values.size() - HISTORY_DAYS)
			series[key] = values
		history[area.id] = series


func figures_for(area_id: int) -> Dictionary:
	return latest.get(area_id, {})


func series_for(area_id: int, key: String) -> PackedFloat32Array:
	return history.get(area_id, {}).get(key, PackedFloat32Array())


## Per-neighborhood daily trips by mode and work-trip minutes.
func _trip_accumulators(region, flow_profile) -> Dictionary:
	var count: int = region.neighborhoods.size()
	var by_mode: Array[PackedFloat32Array] = []
	for mode in range(3):
		var values := PackedFloat32Array()
		values.resize(count)
		by_mode.append(values)
	var work_trips := PackedFloat32Array()
	work_trips.resize(count)
	var work_minutes := PackedFloat32Array()
	work_minutes.resize(count)
	if flow_profile == null:
		return {"by_mode": by_mode, "work_trips": work_trips, "work_minutes": work_minutes}
	if flow_profile.is_compact:
		_compact_trips(region, flow_profile, by_mode, work_trips, work_minutes)
	else:
		_detailed_trips(region, flow_profile, by_mode, work_trips, work_minutes)
	return {"by_mode": by_mode, "work_trips": work_trips, "work_minutes": work_minutes}


func _detailed_trips(region, flow_profile, by_mode: Array[PackedFloat32Array], work_trips: PackedFloat32Array, work_minutes: PackedFloat32Array) -> void:
	var count: int = region.neighborhoods.size()
	var fees: PackedFloat32Array = ModeChoice.parking_fees_by_neighborhood(region)
	var weekend: bool = flow_profile.active_weekend
	var shopping: Array = flow_profile.weekend_shopping_od if weekend else flow_profile.weekday_shopping_od
	var social: Array = flow_profile.weekend_social_od if weekend else flow_profile.weekday_social_od
	var work: Array = flow_profile.daily_work_od
	for origin in range(mini(count, work.size())):
		var origin_position: Vector2 = region.neighborhoods[origin].position_km
		var times: PackedFloat32Array = region.travel_times[origin] if origin < region.travel_times.size() else PackedFloat32Array()
		for destination in range(mini(count, work[origin].size())):
			var work_count: float = work[origin][destination]
			var other: float = (shopping[origin][destination] if origin < shopping.size() else 0.0) + (social[origin][destination] if origin < social.size() else 0.0)
			if work_count + other <= 0.0:
				continue
			var distance: float = origin_position.distance_to(region.neighborhoods[destination].position_km)
			var car_minutes: float = times[destination] if destination < times.size() and times[destination] < UNREACHABLE_MINUTES else -1.0
			_add_trips(origin, work_count, other, distance, fees[destination], car_minutes, by_mode, work_trips, work_minutes)


func _compact_trips(region, flow_profile, by_mode: Array[PackedFloat32Array], work_trips: PackedFloat32Array, work_minutes: PackedFloat32Array) -> void:
	var city_count: int = region.cities.size()
	var fees: PackedFloat32Array = ModeChoice.parking_fees_by_city(region)
	var work: Array = flow_profile.compact_city_od.get(FlowProfile.WORK, [])
	var shopping: Array = flow_profile.compact_city_od.get(FlowProfile.COMMERCIAL, [])
	var social: Array = flow_profile.compact_city_od.get(FlowProfile.SOCIAL, [])
	if work.is_empty():
		return
	# City sums first, then spread to each city's neighborhoods by population.
	var city_modes: Array[PackedFloat32Array] = []
	for mode in range(3):
		var values := PackedFloat32Array()
		values.resize(city_count)
		city_modes.append(values)
	var city_work := PackedFloat32Array()
	city_work.resize(city_count)
	var city_minutes := PackedFloat32Array()
	city_minutes.resize(city_count)
	for origin in range(mini(city_count, work.size())):
		var work_row: PackedFloat32Array = work[origin]
		var origin_center: Vector2 = region.cities[origin]["center_km"]
		var times: PackedFloat32Array = region.city_travel_times[origin] if origin < region.city_travel_times.size() else PackedFloat32Array()
		for destination in range(mini(city_count, work_row.size())):
			var work_count: float = work_row[destination]
			var other: float = shopping[origin][destination] + social[origin][destination]
			if work_count + other <= 0.0:
				continue
			# Same-city trips stay inside the city: use a typical intra-city distance.
			var distance: float = maxf(2.5, origin_center.distance_to(region.cities[destination]["center_km"]))
			var car_minutes: float = times[destination] if origin != destination and destination < times.size() and times[destination] < UNREACHABLE_MINUTES else -1.0
			_add_trips(origin, work_count, other, distance, fees[destination], car_minutes, city_modes, city_work, city_minutes)
	for city_index in range(city_count):
		var population := 0.0
		for neighborhood_id in region.cities[city_index]["neighborhood_ids"]:
			population += region.neighborhoods[neighborhood_id].population
		for neighborhood_id in region.cities[city_index]["neighborhood_ids"]:
			var weight: float = region.neighborhoods[neighborhood_id].population / population if population > 0.0 else 0.0
			for mode in range(3):
				by_mode[mode][neighborhood_id] = city_modes[mode][city_index] * weight
			work_trips[neighborhood_id] = city_work[city_index] * weight
			work_minutes[neighborhood_id] = city_minutes[city_index] * weight


func _add_trips(origin: int, work_count: float, other: float, distance: float, parking_fee: float, car_minutes: float, by_mode: Array[PackedFloat32Array], work_trips: PackedFloat32Array, work_minutes: PackedFloat32Array) -> void:
	var split: Vector3 = ModeChoice.shares(distance, parking_fee, 1.0, car_minutes)
	var total: float = work_count + other
	by_mode[ModeChoice.CAR][origin] += total * split.x
	by_mode[ModeChoice.TRANSIT][origin] += total * split.y
	by_mode[ModeChoice.ACTIVE][origin] += total * split.z
	if work_count > 0.0:
		var minutes: Vector3 = ModeChoice.mode_minutes(distance, car_minutes)
		var experienced: float = split.x * minutes.x + split.z * minutes.z
		if is_finite(minutes.y):
			experienced += split.y * minutes.y
		work_trips[origin] += work_count
		work_minutes[origin] += work_count * experienced


## Length-weighted peak volume/capacity of roads touching each city.
func _road_use_by_city(region, traffic_profile) -> Dictionary:
	var city_count: int = region.cities.size()
	var weighted := PackedFloat32Array()
	weighted.resize(city_count)
	var lengths := PackedFloat32Array()
	lengths.resize(city_count)
	if traffic_profile == null or traffic_profile.hourly_volumes.size() < 24:
		return {"weighted": weighted, "lengths": lengths}
	for index in range(region.road_links.size()):
		var link = region.road_links[index]
		var city_id: int = region.road_nodes[link.from_node_id].city_id
		if city_id < 0:
			city_id = region.road_nodes[link.to_node_id].city_id
		if city_id < 0:
			continue
		var capacity: float = RoadGraph.capacity_per_lane(link.road_class) * link.lanes_per_direction
		var peak := 0.0
		for hour in PEAK_HOURS:
			var volumes: PackedVector2Array = traffic_profile.hourly_volumes[hour]
			if index < volumes.size():
				peak = maxf(peak, maxf(volumes[index].x, volumes[index].y) / maxf(1.0, capacity))
		weighted[city_id] += link.length_km * minf(2.0, peak)
		lengths[city_id] += link.length_km
	return {"weighted": weighted, "lengths": lengths}


func _area_figures(region, area, trips: Dictionary, roads: Dictionary) -> Dictionary:
	var totals: Dictionary = region.get_jurisdiction_totals(area.id)
	var modes := Vector3.ZERO
	var work := 0.0
	var minutes := 0.0
	var cities: Dictionary = {}
	for neighborhood_id in area.neighborhood_ids:
		modes += Vector3(trips.by_mode[0][neighborhood_id], trips.by_mode[1][neighborhood_id], trips.by_mode[2][neighborhood_id])
		work += trips.work_trips[neighborhood_id]
		minutes += trips.work_minutes[neighborhood_id]
		var city_id: int = region.neighborhoods[neighborhood_id].city_id
		if city_id >= 0:
			cities[city_id] = true
	var road_weighted := 0.0
	var road_length := 0.0
	for city_id in cities:
		road_weighted += roads.weighted[city_id]
		road_length += roads.lengths[city_id]
	var trip_total: float = modes.x + modes.y + modes.z
	return {
		"population": totals.population,
		"jobs": totals.jobs,
		"households": totals.households,
		"car_share": modes.x / trip_total if trip_total > 0.0 else 0.0,
		"transit_share": modes.y / trip_total if trip_total > 0.0 else 0.0,
		"active_share": modes.z / trip_total if trip_total > 0.0 else 0.0,
		"commute_minutes": minutes / work if work > 0.0 else 0.0,
		"peak_road_use": road_weighted / road_length if road_length > 0.0 else 0.0,
	}
