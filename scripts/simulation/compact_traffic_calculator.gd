extends RefCounted

const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const FlowProfile = preload("res://scripts/simulation/flow_profile.gd")
const FiscalCalculator = preload("res://scripts/simulation/fiscal_calculator.gd")
const UrbanRouting = preload("res://scripts/simulation/urban_routing.gd")
const ModeChoice = preload("res://scripts/simulation/mode_choice.gd")


static func prepare_routes(region, state, previous_state = null) -> void:
	if previous_state != null and previous_state.link_ids == state.link_ids and not previous_state.compact_trees_by_mode.is_empty():
		state.compact_trees_by_mode = previous_state.compact_trees_by_mode
		return
	var city_nodes := PackedInt32Array()
	for node_id in region.city_route_node_ids:
		city_nodes.append(node_id)
	var costs: PackedVector2Array = RoadGraph.free_flow_costs(region)
	state.compact_trees_by_mode = {
		"city_nodes": city_nodes,
		"city_trees": RoadGraph.group_route_trees(region, costs, city_nodes),
	}




static func build_hour(region, profile, state, mode: int, hour: int) -> void:
	if mode == 2 and hour >= 0 and hour < state.compact_hourly_links.size() and not state.compact_hourly_links[hour].is_empty():
		state.cached_links = state.compact_hourly_links[hour]
		state.profile.hourly_volumes[hour] = state.cached_links
		state.cached_revenue = state.compact_hourly_revenue[hour]
		state.cached_hour = hour
		state.cached_mode = mode
		return
	if state.compact_trees_by_mode.is_empty():
		prepare_routes(region, state)
	var stage_start: int = Time.get_ticks_usec()
	# Large worlds keep the inter-city layer at city gateways for every time step;
	# trips inside a city go to its streets through UrbanRouting.
	var group_count: int = region.cities.size()
	var grouped: Array[PackedFloat32Array] = []
	var daily_od: Dictionary = profile.compact_city_od
	var work_daily: Array = daily_od[FlowProfile.WORK]
	var shopping_daily: Array = daily_od[FlowProfile.COMMERCIAL]
	var social_daily: Array = daily_od[FlowProfile.SOCIAL]
	var work_curves: Dictionary = profile.compact_curves[FlowProfile.WORK]
	var shopping_curves: Dictionary = profile.compact_curves[FlowProfile.COMMERCIAL]
	var social_curves: Dictionary = profile.compact_curves[FlowProfile.SOCIAL]
	var work_out: float = 1.0 / 24.0 if hour == 24 else work_curves["out"][hour]
	var work_back: float = 1.0 / 24.0 if hour == 24 else work_curves["back"][hour]
	var shopping_out: float = 1.0 / 24.0 if hour == 24 else shopping_curves["out"][hour]
	var shopping_back: float = 1.0 / 24.0 if hour == 24 else shopping_curves["back"][hour]
	var social_out: float = 1.0 / 24.0 if hour == 24 else social_curves["out"][hour]
	var social_back: float = 1.0 / 24.0 if hour == 24 else social_curves["back"][hour]
	var centers := PackedVector2Array()
	centers.resize(group_count)
	var parking_fees: PackedFloat32Array = ModeChoice.parking_fees_by_city(region)
	for _group_id in range(group_count):
		var row := PackedFloat32Array()
		row.resize(group_count)
		grouped.append(row)
		centers[_group_id] = region.cities[_group_id]["center_km"]
	for origin_group in range(group_count):
		var work_origin: PackedFloat32Array = work_daily[origin_group]
		var shopping_origin: PackedFloat32Array = shopping_daily[origin_group]
		var social_origin: PackedFloat32Array = social_daily[origin_group]
		var grouped_origin: PackedFloat32Array = grouped[origin_group]
		for destination_group in range(group_count):
			if origin_group == destination_group:
				continue
			var work: float = work_origin[destination_group] * work_out + work_daily[destination_group][origin_group] * work_back
			var shopping: float = shopping_origin[destination_group] * shopping_out + shopping_daily[destination_group][origin_group] * shopping_back
			var social: float = social_origin[destination_group] * social_out + social_daily[destination_group][origin_group] * social_back
			if work + shopping + social < 0.00001:
				continue
			var distance: float = centers[origin_group].distance_to(centers[destination_group])
			var car_share: float = ModeChoice.car_share(distance, parking_fees[destination_group])
			grouped_origin[destination_group] = car_share * (work / 1.2 + shopping / 1.5 + social / 1.8)
	_record_stage(state, "group_demand", stage_start)
	stage_start = Time.get_ticks_usec()
	var volumes: PackedVector2Array = RoadGraph.assign_group_volumes(region, state.compact_trees_by_mode["city_nodes"], grouped, state.compact_trees_by_mode["city_trees"])
	_record_stage(state, "group_routes", stage_start)
	stage_start = Time.get_ticks_usec()
	UrbanRouting.assign_local(region, profile, hour, volumes)
	_record_stage(state, "city_streets", stage_start)
	stage_start = Time.get_ticks_usec()
	state.cached_links = volumes
	if hour < 24:
		state.profile.hourly_volumes[hour] = volumes.duplicate()
	state.cached_revenue = _hourly_revenue(region, profile, hour)
	_record_stage(state, "revenue", stage_start)
	state.cached_hour = hour
	state.cached_mode = mode


static func _hourly_revenue(region, profile, hour: int) -> Dictionary:
	var fiscal: Dictionary = {}
	var shopping_curve: float = 1.0 / 24.0 if hour == 24 else profile.compact_curves[FlowProfile.COMMERCIAL]["out"][hour]
	var work_curve: float = 1.0 / 24.0 if hour == 24 else profile.compact_curves[FlowProfile.WORK]["out"][hour]
	var social_curve: float = 1.0 / 24.0 if hour == 24 else profile.compact_curves[FlowProfile.SOCIAL]["out"][hour]
	var shopping_destinations: PackedFloat32Array = profile.compact_destination_daily[FlowProfile.COMMERCIAL]
	var work_destinations: PackedFloat32Array = profile.compact_destination_daily[FlowProfile.WORK]
	var social_destinations: PackedFloat32Array = profile.compact_destination_daily[FlowProfile.SOCIAL]
	var sales_base := PackedFloat32Array()
	var city_arrivals := PackedFloat32Array()
	sales_base.resize(region.county_ids.size())
	city_arrivals.resize(region.cities.size())
	for neighborhood in region.neighborhoods:
		var neighborhood_id: int = neighborhood.id
		var destination_visits: float = shopping_destinations[neighborhood_id] * shopping_curve
		sales_base[neighborhood.county_id] += destination_visits * maxf(10.0, float(neighborhood.average_monthly_income) * FiscalCalculator.SHOPPING_SPEND_INCOME_SHARE)
		var arrivals: float = 0.5 * (work_destinations[neighborhood_id] * work_curve + destination_visits + social_destinations[neighborhood_id] * social_curve)
		city_arrivals[neighborhood.city_id] += arrivals
		var district = region.jurisdictions[neighborhood.jurisdiction_id]
		if district.parking_fee > 0.0:
			_credit(fiscal, district.id, "fee", arrivals * district.parking_fee)
	for county_index in range(region.county_ids.size()):
		var county_id: int = region.county_ids[county_index]
		_credit(fiscal, county_id, "sales", sales_base[county_index] * region.jurisdictions[county_id].sales_tax_rate)
	for city_index in range(region.cities.size()):
		var city_id: int = region.city_jurisdiction_ids[city_index]
		if region.jurisdictions[city_id].parking_fee > 0.0:
			_credit(fiscal, city_id, "fee", city_arrivals[city_index] * region.jurisdictions[city_id].parking_fee)
	return fiscal


static func _credit(fiscal: Dictionary, area_id: int, kind: String, amount: float) -> void:
	if amount <= 0.0:
		return
	if not fiscal.has(area_id):
		fiscal[area_id] = {"sales": 0.0, "fee": 0.0}
	fiscal[area_id][kind] += amount


static func _record_stage(state, label: String, started: int) -> void:
	state.stage_totals_us[label] = int(state.stage_totals_us.get(label, 0)) + Time.get_ticks_usec() - started
