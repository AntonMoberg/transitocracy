extends SceneTree
## A bus line shifts trips to transit, its preview predicts that shift, road demand
## falls, and the city pays to run it and collects fares.

const RegionGenerator = preload("res://scripts/simulation/region_generator.gd")
const RoadNetworkGenerator = preload("res://scripts/simulation/road_network_generator.gd")
const AccessibilityCalculator = preload("res://scripts/simulation/accessibility_calculator.gd")
const NeighborhoodDynamics = preload("res://scripts/simulation/neighborhood_dynamics.gd")
const TripFlowCalculator = preload("res://scripts/simulation/trip_flow_calculator.gd")
const MultiScaleTraffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const MultiScaleDayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")
const CalendarClock = preload("res://scripts/simulation/calendar_clock.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")
const TripChoices = preload("res://scripts/simulation/trip_choices.gd")
const UrbanRouting = preload("res://scripts/simulation/urban_routing.gd")
const RegionSnapshot = preload("res://scripts/simulation/region_snapshot.gd")
const TransitTool = preload("res://scripts/game/transit_tool.gd")
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var region = RegionGenerator.generate_region(1729)
	RoadNetworkGenerator.generate(region)
	AccessibilityCalculator.recalculate(region)
	NeighborhoodDynamics.initialize(region)
	var clock = CalendarClock.new()
	var flow = TripFlowCalculator.build(region)
	TripFlowCalculator.populate_day(flow, region.generation_seed, clock.unix_seconds, clock.is_weekend())
	var state = MultiScaleTraffic.new_day(region, flow, clock.unix_seconds)
	var city_id: int = busiest_city(region)
	var points: Array = stop_points_across(region, city_id, 7)
	var plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.BUS, points)
	_check(plan.ok, "a bus line can be planned across the city (%s)" % plan.get("reason", ""))
	if not plan.ok:
		quit(1)
		return
	var line: Dictionary = plan.line
	_check(line.stop_points.size() >= 4 and line.length_km > 1.0, "the line has several stops and follows roads (%d stops, %.1f km)" % [line.stop_points.size(), line.length_km])
	_check(not TransitNetwork.plan_line(region, TransitNetwork.BUS, [points[0]]).ok, "one stop is not a line")

	var locals: Array = local_street_midpoints(region, city_id)
	_check(locals.size() == 2, "the city has built local streets")
	if locals.size() == 2:
		var local_plan: Dictionary = TransitNetwork.plan_line(region, TransitNetwork.BUS, [locals[0] + Vector2(0.03, 0.02), locals[1]])
		_check(local_plan.ok, "a line can run between two local streets (%s)" % local_plan.get("reason", ""))
		if local_plan.ok:
			var snapped: Vector2 = local_plan.line.stop_points[0]
			_check(snapped.distance_to(locals[0]) < 0.06, "a stop snaps to the middle of a local street, not a junction (%.3f km off)" % snapped.distance_to(locals[0]))
			_check(local_plan.line.path_points[0].distance_to(snapped) < 0.001, "the line starts at the stop on the local street")
	_check(TransitNetwork.snap_stop(region, region.cities[city_id]["center_km"] + Vector2(500, 500), city_id).is_empty(), "clicks far from streets do not place stops")
	var preview: Dictionary = TransitTool.predict(region, flow, line)
	print("Trips between the line's %d neighborhoods (%.0f a day): transit %.3f -> %.3f, car %.3f -> %.3f" % [preview.served.size(), preview.line_trips, preview.line_before.y, preview.line_after.y, preview.line_before.x, preview.line_after.x])
	_check(preview.line_after.y >= preview.line_before.y * 1.15, "the line visibly raises transit use on the trips it can carry")
	print("Preview: %.0f riders, car trips %+.0f, transit trips %+.0f, commute %+.2f min, transit share %.3f -> %.3f" % [preview.riders, preview.car_trips_delta, preview.transit_trips_delta, preview.commute_delta, preview.before.transit_share, preview.after.transit_share])
	_check(preview.riders > 50.0, "the preview expects riders")
	_check(preview.transit_trips_delta > 0.0 and preview.car_trips_delta < 0.0, "the preview moves trips from cars to transit")

	var demand_before: float = _car_demand(state)
	var treasury_before: float = region.jurisdictions[region.city_jurisdiction_ids[city_id]].treasury
	var stored: Dictionary = TransitNetwork.add_line(region, line, state.day_key)
	_check(region.transit_lines.size() == 1 and int(stored.id) == 0, "the line is stored with an id")
	_check(region.jurisdictions[region.city_jurisdiction_ids[city_id]].treasury < treasury_before, "building charges the city")
	var actual: Dictionary = TripChoices.totals(region, TripChoices.daily(region, flow, null, [city_id]), [city_id])
	_check(absf(actual.transit_trips - preview.after.transit_trips) < 0.5 and absf(actual.car_trips - preview.after.car_trips) < 0.5, "the built line gives exactly the predicted trips")
	MultiScaleTraffic.refresh_demand(region, flow, state)
	var demand_after: float = _car_demand(state)
	print("Car trips on roads per day: %.0f -> %.0f" % [demand_before, demand_after])
	_check(demand_after < demand_before, "fewer cars use the roads once the line runs")

	var shares_with_line: Dictionary = UrbanRouting.local_car_shares(region)
	var copy = RegionSnapshot.copy_region(region)
	copy.transit_lines.clear()
	copy.transit_revision += 1
	var shares_without: Dictionary = UrbanRouting.local_car_shares(copy)
	var lower := 0
	for index in range(shares_with_line[city_id].size()):
		if shares_with_line[city_id][index] < shares_without[city_id][index] - 0.001:
			lower += 1
	_check(lower > 0, "large-world local streets also lose car trips on served pairs (%d pairs)" % lower)
	_check(RegionSnapshot.copy_region(region).transit_lines.size() == 1, "snapshots keep transit lines")

	MultiScaleDayCalculator.settle_transit(region, flow)
	var city_area = region.jurisdictions[region.city_jurisdiction_ids[city_id]]
	_check(float(region.transit_riders.get(0, 0.0)) > 50.0, "daily riders are recorded")
	_check(city_area.daily_transit_revenue > 0.0 and city_area.daily_transit_expense > 0.0, "the city collects fares and pays to run the line")
	var frequent_before: float = float(region.transit_riders.get(0, 0.0))
	TransitNetwork.set_headway(region, 0, 4.0)
	MultiScaleDayCalculator.settle_transit(region, flow)
	_check(float(region.transit_riders.get(0, 0.0)) > frequent_before, "running buses more often attracts riders")
	_check(TransitNetwork.remove_line(region, 0) and region.transit_lines.is_empty(), "lines can be removed")
	if failures == 0:
		print("Transit line smoke checks passed.")
	quit(1 if failures > 0 else 0)


static func busiest_city(region) -> int:
	var best := 0
	for city in region.cities:
		if city["neighborhood_ids"].size() > region.cities[best]["neighborhood_ids"].size():
			best = city["id"]
	return best


## Stop positions spread across a city's built-up neighborhoods, edge to edge,
## each snapped onto the nearest street.
static func stop_points_across(region, city_id: int, count: int, mode: String = TransitNetwork.BUS) -> Array:
	var places: Array = []
	for neighborhood_id in region.cities[city_id]["neighborhood_ids"]:
		if region.neighborhoods[neighborhood_id].street_layout != null:
			places.append(region.neighborhoods[neighborhood_id].position_km)
	var middle := Vector2.ZERO
	for place in places:
		middle += place / float(places.size())
	var first: Vector2 = places[0]
	for place in places:
		if place.distance_to(middle) > first.distance_to(middle):
			first = place
	var last: Vector2 = places[0]
	for place in places:
		if place.distance_to(first) > last.distance_to(first):
			last = place
	# Trams keep to main streets: run along the town's founding cross.
	var city: Dictionary = region.cities[city_id]
	if mode == TransitNetwork.TRAM and city.has("frame_km"):
		var reach: float = maxf(0.4, city.frame_km.size.x * 0.5 - 0.7)
		first = city.center_km - city.street_axis * reach
		last = city.center_km + city.street_axis * reach
	var points: Array = []
	for step in range(count):
		var stop: Dictionary = TransitNetwork.snap_stop(region, first.lerp(last, float(step) / float(count - 1)), city_id, mode)
		if not stop.is_empty():
			points.append(stop.point)
	return points


## Midpoints of two built local streets in the city, far apart from each other.
static func local_street_midpoints(region, city_id: int) -> Array:
	var found: Array = []
	for neighborhood_id in region.cities[city_id]["neighborhood_ids"]:
		var neighborhood = region.neighborhoods[neighborhood_id]
		var layout = neighborhood.street_layout
		if layout == null or neighborhood.development_plan == null:
			continue
		for edge_id in range(layout.edges.size()):
			if layout.classes[edge_id] != "Local" or layout.phases[edge_id] > neighborhood.development_plan.completed_phase or layout.closed_edges.has(edge_id):
				continue
			var edge: Vector2 = layout.edges[edge_id]
			if layout.edge_paths.has(edge_id) or layout.nodes[int(edge.x)].distance_to(layout.nodes[int(edge.y)]) < 0.08:
				continue
			var middle: Vector2 = layout.nodes[int(edge.x)].lerp(layout.nodes[int(edge.y)], 0.5)
			if found.is_empty() or middle.distance_to(found[0]) > 0.8:
				found.append(middle)
				break
		if found.size() == 2:
			return found
	return found


static func _car_demand(state) -> float:
	var total := 0.0
	for matrix in state.hourly_demand:
		for row in matrix:
			for value in row:
				total += value
	return total


func _check(condition: bool, description: String) -> void:
	if not condition:
		failures += 1
		push_error(description)
