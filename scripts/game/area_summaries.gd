extends RefCounted
## Daily key figures for every jurisdiction, with a rolling history for sparklines.
##
## Figures come from the current region, its daily trip flows (split by ModeChoice)
## and the traffic profile. Neighborhood figures roll up to every containing area,
## so a city, county, region and the state always agree with their parts.

const TripChoices = preload("res://scripts/simulation/trip_choices.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")

const HISTORY_DAYS = 30
const PEAK_HOURS = [7, 8, 16, 17]
const KEYS = ["population", "jobs", "households", "car_share", "transit_share", "active_share", "commute_minutes", "peak_road_use"]

var last_day_key: int = -1
## jurisdiction id -> latest figures (Dictionary keyed by KEYS)
var latest: Dictionary = {}
## jurisdiction id -> {key: PackedFloat32Array}, oldest first
var history: Dictionary = {}
## line id -> riders on the last recorded day
var last_line_riders: Dictionary = {}


func clear() -> void:
	last_day_key = -1
	latest.clear()
	history.clear()
	last_line_riders.clear()


func record(region, flow_profile, traffic_profile, day_key: int) -> void:
	last_day_key = day_key
	var roads: Dictionary = _road_use_by_city(region, traffic_profile)
	# Buses and trams run slower tomorrow on streets that were crowded today.
	var uses: Dictionary = {}
	for city_id in range(region.cities.size()):
		if roads.lengths[city_id] > 0.0:
			uses[city_id] = snappedf(roads.weighted[city_id] / roads.lengths[city_id], 0.01)
	region.set_meta("city_peak_road_use", uses)
	var trips: Dictionary = TripChoices.daily(region, flow_profile)
	last_line_riders = trips.line_riders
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
