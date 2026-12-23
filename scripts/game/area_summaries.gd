extends RefCounted
## Daily key figures for every jurisdiction, with a rolling history for sparklines.
##
## Figures come from the current region, its daily trip flows (split by ModeChoice)
## and the traffic profile. Neighborhood figures roll up to every containing area,
## so a city, county, region and the state always agree with their parts.

const TripChoices = preload("res://scripts/simulation/trip_choices.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const Summaries = preload("res://scripts/cs/sim/Summaries.cs")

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
## Each road link's city and length, while the roads' geometry stays (link_key).
var link_key: int = 0
var link_city := PackedInt32Array()
var link_length := PackedFloat32Array()


func clear() -> void:
	last_day_key = -1
	latest.clear()
	history.clear()
	last_line_riders.clear()


## `capacities`: each road link's cars an hour as the day's traffic had them
## (MultiScaleTraffic's link_capacity_hr); without, worked out from the roads.
func record(region, flow_profile, traffic_profile, day_key: int, capacities: PackedFloat32Array = PackedFloat32Array()) -> void:
	last_day_key = day_key
	var roads: Dictionary = _road_use_by_city(region, traffic_profile, capacities)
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


## Length-weighted peak volume/capacity of roads touching each city, in C#
## (Summaries.RoadUse). Each link's city and length are kept while the roads'
## geometry stays; capacities come from the day's traffic (`capacities`, as it
## used them) or, without, from the roads.
func _road_use_by_city(region, traffic_profile, capacities: PackedFloat32Array = PackedFloat32Array()) -> Dictionary:
	var city_count: int = region.cities.size()
	var weighted := PackedFloat32Array()
	weighted.resize(city_count)
	var lengths := PackedFloat32Array()
	lengths.resize(city_count)
	if traffic_profile == null or traffic_profile.hourly_volumes.size() < 24:
		return {"weighted": weighted, "lengths": lengths}
	var key: int = hash([region.get_instance_id(), region.road_geometry_revision, region.road_links.size(), region.road_nodes.size()])
	if key != link_key:
		link_key = key
		link_city = PackedInt32Array()
		link_length = PackedFloat32Array()
		for link in region.road_links:
			var city_id: int = region.road_nodes[link.from_node_id].city_id
			if city_id < 0:
				city_id = region.road_nodes[link.to_node_id].city_id
			link_city.append(city_id)
			link_length.append(link.length_km)
	if capacities.size() != region.road_links.size():
		capacities = PackedFloat32Array()
		for link in region.road_links:
			capacities.append(RoadGraph.link_capacity(link))
	var sums: PackedFloat32Array = Summaries.new().RoadUse(link_city, capacities, link_length, traffic_profile.hourly_volumes, PackedInt32Array(PEAK_HOURS), city_count)
	return {"weighted": sums.slice(0, city_count), "lengths": sums.slice(city_count)}


func _area_figures(region, area, trips: Dictionary, roads: Dictionary) -> Dictionary:
	# One pass over the area's neighbourhoods (as get_jurisdiction_totals, and
	# the trips): this runs for every area in the frame at midnight.
	var population := 0
	var jobs := 0
	var households := 0
	var modes := Vector3.ZERO
	var work := 0.0
	var minutes := 0.0
	var cities: Dictionary = {}
	var car: PackedFloat32Array = trips.by_mode[0]
	var transit: PackedFloat32Array = trips.by_mode[1]
	var active: PackedFloat32Array = trips.by_mode[2]
	var work_trips: PackedFloat32Array = trips.work_trips
	var work_minutes: PackedFloat32Array = trips.work_minutes
	for neighborhood_id in area.neighborhood_ids:
		var neighborhood = region.neighborhoods[neighborhood_id]
		population += neighborhood.population
		jobs += neighborhood.jobs
		households += neighborhood.households
		modes += Vector3(car[neighborhood_id], transit[neighborhood_id], active[neighborhood_id])
		work += work_trips[neighborhood_id]
		minutes += work_minutes[neighborhood_id]
		if neighborhood.city_id >= 0:
			cities[neighborhood.city_id] = true
	var road_weighted := 0.0
	var road_length := 0.0
	for city_id in cities:
		road_weighted += roads.weighted[city_id]
		road_length += roads.lengths[city_id]
	var trip_total: float = modes.x + modes.y + modes.z
	return {
		"population": population,
		"jobs": jobs,
		"households": households,
		"car_share": modes.x / trip_total if trip_total > 0.0 else 0.0,
		"transit_share": modes.y / trip_total if trip_total > 0.0 else 0.0,
		"active_share": modes.z / trip_total if trip_total > 0.0 else 0.0,
		"commute_minutes": minutes / work if work > 0.0 else 0.0,
		"peak_road_use": road_weighted / road_length if road_length > 0.0 else 0.0,
	}
