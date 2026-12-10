extends RefCounted

const JunctionTypes = preload("res://scripts/simulation/junction_types.gd")
const State = preload("res://scripts/simulation/multiscale_traffic_state.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const RoadTrafficProfile = preload("res://scripts/simulation/road_traffic_profile.gd")
const FiscalCalculator = preload("res://scripts/simulation/fiscal_calculator.gd")
const CompactTrafficCalculator = preload("res://scripts/simulation/compact_traffic_calculator.gd")
const LocalStreetTraffic = preload("res://scripts/simulation/local_street_traffic.gd")
const ModeChoice = preload("res://scripts/simulation/mode_choice.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")

const SimLayers = preload("res://scripts/simulation/sim_layers.gd")

## Time steps. The game speed picks one; it changes how far each update jumps,
## never where cars go. Spatial detail comes from SimLayers and the focus city.
const MINUTE = 1
const HOUR = 2
const DAY = 3
const SECONDS_PER_DAY = 86400


static func new_day(region, flow_profile, unix_seconds: int, previous_state = null, empty_district_only: bool = false):
	var state = State.new()
	state.unix_seconds = unix_seconds
	state.day_key = floori(float(unix_seconds) / float(SECONDS_PER_DAY))
	if previous_state != null:
		state.focus_city_id = previous_state.focus_city_id
	var links: int = region.road_links.size()
	state.queues.resize(links)
	state.last_arrivals.resize(links)
	state.last_served.resize(links)
	state.last_speed_kmh.resize(links)
	var previous_by_id: Dictionary = {}
	if previous_state != null:
		for index in range(previous_state.link_ids.size()):
			previous_by_id[previous_state.link_ids[index]] = previous_state.queues[index]
	for index in range(links):
		var link = region.road_links[index]
		state.link_ids.append(link.id)
		state.queues[index] = previous_by_id.get(link.id, Vector2.ZERO)
		state.last_speed_kmh[index] = Vector2(RoadGraph.free_speed_kmh(link.road_class), RoadGraph.free_speed_kmh(link.road_class))
	state.link_capacity_hr.resize(links)
	state.link_from_nodes.resize(links)
	state.link_to_nodes.resize(links)
	state.free_link_costs = RoadGraph.free_flow_costs(region)
	for index in range(links):
		var link = region.road_links[index]
		state.link_capacity_hr[index] = RoadGraph.capacity_per_lane(link.road_class) * link.lanes_per_direction
		state.link_from_nodes[index] = link.from_node_id
		state.link_to_nodes[index] = link.to_node_id
	if region.is_large_scale:
		CompactTrafficCalculator.prepare_routes(region, state, previous_state)
	elif previous_state != null and previous_state.link_ids == state.link_ids and not previous_state.free_pair_times.is_empty():
		state.free_pair_times = previous_state.free_pair_times
		state.paths_by_mode = previous_state.paths_by_mode.duplicate()
		if previous_state.free_pair_times.size() != region.neighborhoods.size():
			if empty_district_only:
				state.free_pair_times = preload("res://scripts/simulation/trip_flow_calculator.gd").extend_matrix(previous_state.free_pair_times, region.neighborhoods.size(), 1000000.0)
				for i in range(previous_state.free_pair_times.size(), region.neighborhoods.size()):
					state.free_pair_times[i][i] = region.neighborhoods[i].access_minutes * 2.0
				for mode in state.paths_by_mode:
					var rows: Array = []
					var old: Array = state.paths_by_mode[mode]
					for i in range(region.neighborhoods.size()):
						var row: Array = old[i].duplicate() if i < old.size() else []
						while row.size() < region.neighborhoods.size():
							var empty: Array[Vector2i] = []
							row.append(empty)
						rows.append(row)
					state.paths_by_mode[mode] = rows
			else:
				var routes: Dictionary = RoadGraph.route_pairs(region, state.free_link_costs, [], true)
				state.free_pair_times = routes.times
				state.paths_by_mode = {0: routes.paths}
	else:
		var free_routes: Dictionary = RoadGraph.route_pairs(region, RoadGraph.free_flow_costs(region), [], true)
		state.free_pair_times = free_routes["times"]
		state.paths_by_mode[0] = free_routes["paths"]
	_prepare_junctions(region, state)
	state.profile = _new_profile(region, state)
	if not region.is_large_scale:
		_precompute_demand(region, flow_profile, state)
	state.first_recorded_bin = clampi(floori(float(unix_seconds % SECONDS_PER_DAY) / 900.0), 0, 95)
	state.next_bin = state.first_recorded_bin + 1
	state.profile.first_recorded_bin = state.first_recorded_bin
	state.profile.recorded_bin = state.next_bin
	LocalStreetTraffic.prepare(region, state, previous_state)
	return state


static func _prepare_junctions(region, state) -> void:
	state.junction_capacity_hr.resize(region.road_nodes.size())
	for link in region.road_links:
		var capacity: float = RoadGraph.capacity_per_lane(link.road_class) * link.lanes_per_direction
		state.junction_capacity_hr[link.from_node_id] += capacity
		state.junction_capacity_hr[link.to_node_id] += capacity
	# Each junction's automatic control (G6) keeps a share of that capacity.
	var classes: Array = JunctionTypes.approaches(region)
	for node_index in range(region.road_nodes.size()):
		var control: String = JunctionTypes.classify(region.road_nodes[node_index], classes[node_index])
		state.junction_capacity_hr[node_index] *= float(JunctionTypes.CAPACITY_SHARE[control])


static func _new_profile(region, state):
	var profile = RoadTrafficProfile.new()
	profile.active_day_key = state.day_key
	profile.link_ids = state.link_ids.duplicate()
	profile.initial_queues = state.queues.duplicate()
	profile.end_queues = state.queues.duplicate()
	var empty := PackedVector2Array()
	empty.resize(state.link_ids.size())
	var free: PackedVector2Array = state.free_link_costs
	profile.hourly_peak_ratio.resize(24)
	profile.hourly_assignment_gap.resize(24)
	for hour in range(24):
		profile.hourly_volumes.append(empty if region.is_large_scale else empty.duplicate())
		profile.hourly_served.append(empty if region.is_large_scale else empty.duplicate())
		profile.hourly_link_times.append(free if region.is_large_scale else free.duplicate())
		profile.hourly_pair_times.append(state.free_pair_times)
	for bin_index in range(96):
		profile.quarter_hour_queues.append(state.queues if region.is_large_scale else state.queues.duplicate())
		profile.quarter_hour_served.append(empty if region.is_large_scale else empty.duplicate())
		profile.quarter_hour_link_times.append(free if region.is_large_scale else free.duplicate())
	return profile


static func fork_for_day(state):
	# The worker reads a detached traffic snapshot while the UI remains free to
	# change mode or queue a policy at the day boundary.
	var fork = State.new()
	fork.local_districts = LocalStreetTraffic.copy_districts(state.local_districts)
	fork.local_clock = state.local_clock
	fork.focus_city_id = state.focus_city_id
	fork.layers = state.layers
	fork.layer_demand = state.layer_demand.duplicate()
	fork.link_ids = state.link_ids.duplicate()
	fork.queues = state.queues.duplicate()
	fork.free_pair_times = state.free_pair_times
	fork.paths_by_mode = state.paths_by_mode.duplicate()
	fork.compact_trees_by_mode = state.compact_trees_by_mode.duplicate()
	fork.link_capacity_hr = state.link_capacity_hr
	fork.link_from_nodes = state.link_from_nodes
	fork.link_to_nodes = state.link_to_nodes
	fork.free_link_costs = state.free_link_costs
	fork.profile = RoadTrafficProfile.new()
	fork.profile.hourly_pair_times = state.profile.hourly_pair_times.duplicate(true)
	return fork


static func fork_for_week(state):
	# Daily playback and the week producer advance independently. OD demand,
	# routes, and completed pair-time rows are immutable and can be shared.
	var fork = State.new()
	fork.local_districts = LocalStreetTraffic.copy_districts(state.local_districts)
	fork.local_clock = state.local_clock
	fork.focus_city_id = state.focus_city_id
	fork.layers = state.layers
	fork.layer_demand = state.layer_demand.duplicate()
	fork.unix_seconds = state.unix_seconds
	fork.day_key = state.day_key
	fork.next_bin = state.next_bin
	fork.first_recorded_bin = state.first_recorded_bin
	fork.link_ids = state.link_ids.duplicate()
	fork.queues = state.queues.duplicate()
	fork.last_arrivals = state.last_arrivals.duplicate()
	fork.last_served = state.last_served.duplicate()
	fork.last_speed_kmh = state.last_speed_kmh.duplicate()
	fork.cached_hour = state.cached_hour
	fork.cached_mode = state.cached_mode
	fork.cached_links = state.cached_links.duplicate()
	fork.cached_revenue = state.cached_revenue.duplicate(true)
	fork.paths_by_mode = state.paths_by_mode.duplicate()
	fork.compact_trees_by_mode = state.compact_trees_by_mode.duplicate()
	fork.link_capacity_hr = state.link_capacity_hr
	fork.link_from_nodes = state.link_from_nodes
	fork.link_to_nodes = state.link_to_nodes
	fork.free_link_costs = state.free_link_costs
	fork.free_pair_times = state.free_pair_times
	fork.junction_capacity_hr = state.junction_capacity_hr
	fork.hourly_demand = state.hourly_demand.duplicate()
	fork.hourly_fiscal_base = state.hourly_fiscal_base.duplicate()
	fork.departed_trips = state.departed_trips
	fork.served_cars = state.served_cars
	fork.estimated = state.estimated
	fork.has_live_sample = state.has_live_sample
	var profile = RoadTrafficProfile.new()
	var old = state.profile
	profile.active_day_key = old.active_day_key
	profile.first_recorded_bin = old.first_recorded_bin
	profile.recorded_bin = old.recorded_bin
	profile.link_ids = old.link_ids.duplicate()
	profile.hourly_volumes = old.hourly_volumes.duplicate()
	profile.hourly_link_times = old.hourly_link_times.duplicate()
	profile.hourly_pair_times = old.hourly_pair_times.duplicate()
	profile.hourly_peak_ratio = old.hourly_peak_ratio.duplicate()
	profile.hourly_assignment_gap = old.hourly_assignment_gap.duplicate()
	profile.initial_queues = old.initial_queues.duplicate()
	profile.quarter_hour_queues = old.quarter_hour_queues.duplicate()
	if not state.compact_trees_by_mode.is_empty():
		profile.quarter_hour_served = old.quarter_hour_served.duplicate()
		profile.quarter_hour_link_times = old.quarter_hour_link_times.duplicate()
		profile.hourly_served = old.hourly_served.duplicate()
	else:
		for row in old.quarter_hour_served:
			profile.quarter_hour_served.append(row.duplicate())
		for row in old.quarter_hour_link_times:
			profile.quarter_hour_link_times.append(row.duplicate())
		for row in old.hourly_served:
			profile.hourly_served.append(row.duplicate())
	profile.end_queues = old.end_queues.duplicate()
	fork.profile = profile
	return fork


static func invalidate(state) -> void:
	state.cached_hour = -1
	state.paths_by_mode.clear()
	state.compact_trees_by_mode.clear()


## Route the given city's neighborhoods individually (SimLayers.NO_FOCUS for none).
static func set_focus(state, city_id: int) -> void:
	if state.focus_city_id == city_id:
		return
	state.focus_city_id = city_id
	state.layers = {}
	state.layer_demand = {}
	state.cached_hour = -1


static func layers_for(region, state) -> Dictionary:
	if state.layers.is_empty() or state.layers.group_of.size() != region.neighborhoods.size():
		state.layers = SimLayers.build(region, state.focus_city_id)
		state.layer_demand = {}
	return state.layers


## A new time step keeps every queue where it is; only the cached hour is rebuilt.
static func change_mode(_region, _flow_profile, state, _old_step: int, new_step: int) -> void:
	state.cached_hour = -1
	state.cached_mode = -1
	state.estimated = new_step >= HOUR
## defer_finish leaves an hour's summary to finish_pending_hour (except at the
## end of the day), so the game can spread the work over frames between steps.
static func advance(region, flow_profile, state, target_seconds: int, mode: int, defer_finish: bool = false) -> void:
	_finish_pending_hour(region, state)
	var day_end: int = (state.day_key + 1) * SECONDS_PER_DAY
	if region.is_large_scale and mode == DAY and target_seconds >= day_end:
		_advance_compact_day(region, flow_profile, state, day_end)
		LocalStreetTraffic.advance_to(region, flow_profile, state, state.unix_seconds)
		return
	while state.unix_seconds < mini(target_seconds, day_end):
		if FiscalCalculator.apply_due_policies(region, state.unix_seconds):
			invalidate(state)
		var hour: int = (state.unix_seconds % SECONDS_PER_DAY) / 3600
		if state.cached_hour != hour or state.cached_mode != mode:
			var build_started: int = Time.get_ticks_usec()
			_build_hour(region, flow_profile, state, mode, hour)
			if region.is_large_scale:
				state.stage_totals_us["build_hour"] = int(state.stage_totals_us.get("build_hour", 0)) + Time.get_ticks_usec() - build_started
		var hour_end: int = state.day_key * SECONDS_PER_DAY + (hour + 1) * 3600
		var coarse_hour: bool = region.is_large_scale and mode >= HOUR and state.unix_seconds % 3600 == 0 and target_seconds - state.unix_seconds >= 3600
		var bin_end: int = hour_end if coarse_hour else ((state.unix_seconds / 900) + 1) * 900
		var quantum: int = 3600 if coarse_hour else (60 if mode == MINUTE else 900)
		var step_end: int = mini(target_seconds, mini(day_end, mini(hour_end, mini(bin_end, state.unix_seconds + quantum))))
		if step_end <= state.unix_seconds:
			break
		var first_bin: int = (state.unix_seconds - state.day_key * SECONDS_PER_DAY) / 900
		var links_started: int = Time.get_ticks_usec()
		_advance_links(region, flow_profile, state, hour, step_end - state.unix_seconds)
		if region.is_large_scale:
			state.stage_totals_us["advance_links"] = int(state.stage_totals_us.get("advance_links", 0)) + Time.get_ticks_usec() - links_started
		if coarse_hour:
			var total_served: PackedVector2Array = state.profile.quarter_hour_served[first_bin]
			for link_index in range(total_served.size()):
				total_served[link_index] /= 4.0
			state.profile.quarter_hour_served[first_bin] = total_served
			for offset in range(1, 4):
				state.profile.quarter_hour_queues[first_bin + offset] = state.queues.duplicate()
				state.profile.quarter_hour_served[first_bin + offset] = state.profile.quarter_hour_served[first_bin].duplicate()
				state.profile.quarter_hour_link_times[first_bin + offset] = state.profile.quarter_hour_link_times[first_bin].duplicate()
		state.unix_seconds = step_end
		state.next_bin = mini(96, (state.unix_seconds - state.day_key * SECONDS_PER_DAY) / 900 + 1)
		state.profile.recorded_bin = state.next_bin
		if state.unix_seconds == hour_end and defer_finish and hour_end < day_end and not region.is_large_scale:
			state.pending_finish_hour = hour
		elif state.unix_seconds == hour_end:
			var finish_started: int = Time.get_ticks_usec()
			_finish_hour(region, state, hour)
			if region.is_large_scale:
				state.stage_totals_us["finish_hour"] = int(state.stage_totals_us.get("finish_hour", 0)) + Time.get_ticks_usec() - finish_started
	LocalStreetTraffic.advance_to(region, flow_profile, state, state.unix_seconds)


## Work the next step would otherwise do at an hour's edge, one piece per call
## so the game can run it in frames between steps: the last hour's summary, the
## new hour's link demand, then the local streets' new hour (within a budget).
## True if it did something.
static func prepare_step(region, flow_profile, state, mode: int, budget_usec: int = 3000) -> bool:
	if region.is_large_scale:
		return false
	if _finish_pending_hour(region, state):
		return true
	var hour: int = (state.unix_seconds % SECONDS_PER_DAY) / 3600
	if state.cached_hour != hour or state.cached_mode != mode:
		_build_hour(region, flow_profile, state, mode, hour)
		return true
	return LocalStreetTraffic.prepare_hour(region, flow_profile, state, budget_usec)


static func _finish_pending_hour(region, state) -> bool:
	if state.pending_finish_hour < 0:
		return false
	var hour: int = state.pending_finish_hour
	state.pending_finish_hour = -1
	_finish_hour(region, state, hour)
	return true


static func _advance_compact_day(region, flow_profile, state, day_end: int) -> void:
	if state.unix_seconds >= day_end:
		return
	FiscalCalculator.apply_due_policies(region, state.unix_seconds)
	var start_bin: int = clampi((state.unix_seconds - state.day_key * SECONDS_PER_DAY) / 900, 0, 95)
	var start_hour: int = floori(float(start_bin) / 4.0)
	var build_started: int = Time.get_ticks_usec()
	CompactTrafficCalculator.build_hour(region, flow_profile, state, DAY, 24)
	state.stage_totals_us["build_hour"] = int(state.stage_totals_us.get("build_hour", 0)) + Time.get_ticks_usec() - build_started
	var previous_departures: float = state.departed_trips
	var links_started: int = Time.get_ticks_usec()
	_advance_links(region, flow_profile, state, start_hour, day_end - state.unix_seconds)
	state.stage_totals_us["advance_links"] = int(state.stage_totals_us.get("advance_links", 0)) + Time.get_ticks_usec() - links_started
	var actual_departures := 0.0
	for hour in range(start_hour, 24):
		actual_departures += flow_profile.hourly_trips[hour]
	state.departed_trips = previous_departures + actual_departures
	var mean_served: PackedVector2Array = state.profile.quarter_hour_served[start_bin].duplicate()
	var remaining_bins: int = 96 - start_bin
	for index in range(mean_served.size()):
		mean_served[index] /= float(remaining_bins)
	var mean_hour: PackedVector2Array = mean_served.duplicate()
	for index in range(mean_hour.size()):
		mean_hour[index] *= 4.0
	var time_row: PackedVector2Array = state.profile.quarter_hour_link_times[start_bin]
	for bin_index in range(start_bin, 96):
		state.profile.quarter_hour_queues[bin_index] = state.queues
		state.profile.quarter_hour_served[bin_index] = mean_served
		state.profile.quarter_hour_link_times[bin_index] = time_row
	for hour in range(start_hour, 24):
		state.profile.hourly_volumes[hour] = state.cached_links
		state.profile.hourly_served[hour] = mean_hour
		state.profile.hourly_link_times[hour] = time_row
		state.profile.hourly_peak_ratio[hour] = state.profile.hourly_peak_ratio[start_hour]
	state.unix_seconds = day_end
	state.next_bin = 96
	state.profile.recorded_bin = 96
	state.estimated = true


static func _advance_links(region, flow_profile, state, hour: int, duration: int) -> void:
	var fraction: float = float(duration) / 3600.0
	var congestion_active: bool = false
	for city_jurisdiction_id in region.city_jurisdiction_ids:
		var city_area = region.jurisdictions[city_jurisdiction_id]
		if city_area.congestion_fee != 0.0 and city_area.is_congestion_hour(hour):
			congestion_active = true
			break
	var bin_index: int = clampi((state.unix_seconds % SECONDS_PER_DAY) / 900, 0, 95)
	var queued: PackedVector2Array = state.queues.duplicate()
	var served_bin: PackedVector2Array = state.profile.quarter_hour_served[bin_index].duplicate()
	var served_hour: PackedVector2Array = state.profile.hourly_served[hour].duplicate()
	var time_bin: PackedVector2Array = state.profile.quarter_hour_link_times[bin_index].duplicate()
	var free: PackedVector2Array = state.free_link_costs
	var provisional := PackedVector2Array()
	provisional.resize(region.road_links.size())
	var node_load := PackedFloat32Array()
	node_load.resize(region.road_nodes.size())
	for index in range(region.road_links.size()):
		var capacity: float = state.link_capacity_hr[index]
		var available: Vector2 = queued[index] + state.cached_links[index] * fraction
		var limit: float = capacity * fraction
		var candidate := Vector2(minf(available.x, limit), minf(available.y, limit))
		provisional[index] = candidate
		node_load[state.link_to_nodes[index]] += candidate.x
		node_load[state.link_from_nodes[index]] += candidate.y
	var node_scale := PackedFloat32Array()
	node_scale.resize(region.road_nodes.size())
	for node_index in range(node_scale.size()):
		node_scale[node_index] = minf(1.0, state.junction_capacity_hr[node_index] * fraction / maxf(0.000001, node_load[node_index]))
	for index in range(region.road_links.size()):
		var link = region.road_links[index]
		var capacity: float = state.link_capacity_hr[index]
		var arrivals: Vector2 = state.cached_links[index] * fraction
		var candidate: Vector2 = provisional[index]
		var served := Vector2(candidate.x * node_scale[state.link_to_nodes[index]], candidate.y * node_scale[state.link_from_nodes[index]])
		var remaining: Vector2 = queued[index] + arrivals - served
		queued[index] = remaining
		served_bin[index] += served
		served_hour[index] += served
		state.last_arrivals[index] = arrivals / maxf(0.000001, fraction)
		state.last_served[index] = served / maxf(0.000001, fraction)
		var minutes := Vector2(free[index].x + 60.0 * remaining.x / maxf(1.0, capacity), free[index].y + 60.0 * remaining.y / maxf(1.0, capacity))
		time_bin[index] = minutes
		state.last_speed_kmh[index] = Vector2(link.length_km * 60.0 / maxf(0.01, minutes.x), link.length_km * 60.0 / maxf(0.01, minutes.y))
		state.profile.hourly_peak_ratio[hour] = maxf(state.profile.hourly_peak_ratio[hour], maxf(arrivals.x, arrivals.y) / maxf(1.0, capacity * fraction))
		if link.toll_forward != 0.0 or link.toll_reverse != 0.0:
			region.jurisdictions[link.owner_jurisdiction_id].daily_fee_revenue += served.x * link.toll_forward + served.y * link.toll_reverse
		if congestion_active:
			var first_city: int = _node_city(region, link.from_node_id)
			var second_city: int = _node_city(region, link.to_node_id)
			if first_city != second_city:
				var forward_city = region.jurisdictions[region.city_jurisdiction_ids[second_city]]
				var reverse_city = region.jurisdictions[region.city_jurisdiction_ids[first_city]]
				if forward_city.is_congestion_hour(hour):
					forward_city.daily_fee_revenue += served.x * forward_city.congestion_fee
				if reverse_city.is_congestion_hour(hour):
					reverse_city.daily_fee_revenue += served.y * reverse_city.congestion_fee
		state.served_cars += served.x + served.y
	state.queues = queued
	state.profile.quarter_hour_queues[bin_index] = queued.duplicate()
	state.profile.quarter_hour_served[bin_index] = served_bin
	state.profile.quarter_hour_link_times[bin_index] = time_bin
	state.profile.hourly_served[hour] = served_hour
	state.profile.end_queues = queued.duplicate()
	state.has_live_sample = true
	state.departed_trips += float(flow_profile.hourly_trips[hour]) * fraction
	for area_id in state.cached_revenue:
		var revenue: Dictionary = state.cached_revenue[area_id]
		var area = region.jurisdictions[int(area_id)]
		area.daily_sales_revenue += float(revenue.get("sales", 0.0)) * fraction
		area.daily_fee_revenue += float(revenue.get("fee", 0.0)) * fraction


static func _finish_hour(region, state, hour: int) -> void:
	var time_sum := PackedVector2Array()
	time_sum.resize(state.queues.size())
	for quarter in range(4):
		var row: PackedVector2Array = state.profile.quarter_hour_link_times[hour * 4 + quarter]
		for index in range(row.size()):
			time_sum[index] += row[index] * 0.25
	state.profile.hourly_link_times[hour] = time_sum
	if region.is_large_scale:
		return
	var layers: Dictionary = layers_for(region, state)
	var group_count: int = layers.gateways.size()
	var representatives: PackedInt32Array = layers.gateways
	var paths: Array = state.paths_by_mode.get(0, [])
	var internal_ratio := PackedFloat32Array()
	var internal_length := PackedFloat32Array()
	internal_ratio.resize(group_count)
	internal_length.resize(group_count)
	for index in range(region.road_links.size()):
		var link = region.road_links[index]
		var group: int = SimLayers.coarse_group_for_link(region, layers, link.from_node_id, link.to_node_id)
		if group < 0:
			continue
		var free_minutes: float = link.length_km * 60.0 / RoadGraph.free_speed_kmh(link.road_class)
		internal_ratio[group] += link.length_km * 0.5 * (time_sum[index].x + time_sum[index].y) / maxf(0.01, free_minutes)
		internal_length[group] += link.length_km
	var factors: Array[PackedFloat32Array] = []
	for source_group in range(group_count):
		var factor_row := PackedFloat32Array()
		factor_row.resize(group_count)
		for target_group in range(group_count):
			if source_group == target_group and internal_length[source_group] > 0.0:
				factor_row[target_group] = clampf(internal_ratio[source_group] / internal_length[source_group], 1.0, 4.0)
				continue
			var source_id: int = representatives[source_group]
			var target_id: int = representatives[target_group]
			var free_minutes: float = state.free_pair_times[source_id][target_id]
			var actual_minutes: float = RoadGraph.LOCAL_ACCESS_MINUTES
			if not paths.is_empty():
				for edge in paths[source_id][target_id]:
					actual_minutes += time_sum[edge.x].x if edge.y == 0 else time_sum[edge.x].y
			factor_row[target_group] = clampf(actual_minutes / maxf(0.01, free_minutes), 1.0, 4.0)
		factors.append(factor_row)
	var pair_times: Array = []
	for origin in range(region.neighborhoods.size()):
		var origin_group: int = layers.group_of[origin]
		var adjusted := PackedFloat32Array()
		adjusted.resize(region.neighborhoods.size())
		for destination in range(region.neighborhoods.size()):
			var destination_group: int = layers.group_of[destination]
			adjusted[destination] = state.free_pair_times[origin][destination] * factors[origin_group][destination_group]
		pair_times.append(adjusted)
	state.profile.hourly_pair_times[hour] = pair_times


## Rebuild today's car demand after transit lines change, keeping queues and time.
static func refresh_demand(region, flow_profile, state) -> void:
	if region.is_large_scale:
		state.cached_hour = -1
		state.compact_hourly_links.clear()
		return
	state.hourly_fiscal_base.clear()
	_precompute_demand(region, flow_profile, state)
	state.layer_demand = {}
	state.cached_hour = -1


static func _precompute_demand(region, flow_profile, state) -> void:
	TransitNetwork.service(region) # build once before the parallel hours read it
	var results: Array = []
	results.resize(24)
	if region.neighborhoods.size() >= 32 and OS.get_processor_count() > 1:
		var workers: int = mini(6, maxi(1, OS.get_processor_count() - 1))
		var task_id: int = WorkerThreadPool.add_group_task(
			func(hour_index: int) -> void:
				results[hour_index] = _build_hour_demand(region, flow_profile, hour_index),
			24, workers, false, "Daily trip aggregation")
		WorkerThreadPool.wait_for_group_task_completion(task_id)
	else:
		for hour_index in range(24):
			results[hour_index] = _build_hour_demand(region, flow_profile, hour_index)
	state.hourly_demand = []
	for result in results:
		state.hourly_demand.append(result["detailed"])
		state.hourly_fiscal_base.append(result["fiscal"])


static func _build_hour_demand(region, flow_profile, hour: int) -> Dictionary:
	var neighborhood_count: int = region.neighborhoods.size()
	var detailed: Array[PackedFloat32Array] = []
	for _index in range(neighborhood_count):
		var row := PackedFloat32Array()
		row.resize(neighborhood_count)
		detailed.append(row)
	var fiscal: Dictionary = {"shopping": {}, "city_parking": {}, "neighborhood_parking": {}}
	var parking_fees: PackedFloat32Array = ModeChoice.parking_fees_by_neighborhood(region)
	var service = TransitNetwork.service(region)
	for origin in range(neighborhood_count):
		var home = region.neighborhoods[origin]
		for destination in range(neighborhood_count):
			if origin == destination:
				var local_shop: float = flow_profile.hourly_shopping_outbound_od[hour][origin][destination]
				if local_shop > 0.0:
					var local_county_id: int = region.jurisdiction_for_neighborhood(destination, "County").id
					fiscal["shopping"][local_county_id] = float(fiscal["shopping"].get(local_county_id, 0.0)) + local_shop * FiscalCalculator.shopping_spend(region, origin)
				continue
			var work: float = flow_profile.hourly_work_od[hour][origin][destination]
			var shop: float = flow_profile.hourly_shopping_od[hour][origin][destination]
			var social: float = flow_profile.hourly_social_od[hour][origin][destination]
			if work + shop + social < 0.00001:
				continue
			var destination_neighborhood = region.neighborhoods[destination]
			var distance: float = home.position_km.distance_to(destination_neighborhood.position_km)
			var share: float = ModeChoice.car_share(distance, parking_fees[destination], 1.0, service.best(origin, destination).x)
			var cars: float = share * (work / 1.2 + shop / 1.5 + social / 1.8)
			var detailed_row: PackedFloat32Array = detailed[origin]
			detailed_row[destination] = cars
			detailed[origin] = detailed_row
			var outbound_shop: float = flow_profile.hourly_shopping_outbound_od[hour][origin][destination]
			var county_id: int = region.jurisdiction_for_neighborhood(destination, "County").id
			fiscal["shopping"][county_id] = float(fiscal["shopping"].get(county_id, 0.0)) + outbound_shop * FiscalCalculator.shopping_spend(region, origin)
			var outbound: float = share * (flow_profile.hourly_work_outbound_od[hour][origin][destination] / 1.2 + outbound_shop / 1.5 + flow_profile.hourly_social_outbound_od[hour][origin][destination] / 1.8)
			var city_id: int = region.city_jurisdiction_ids[destination_neighborhood.city_id]
			var neighborhood_id: int = destination_neighborhood.jurisdiction_id
			fiscal["city_parking"][city_id] = float(fiscal["city_parking"].get(city_id, 0.0)) + outbound
			fiscal["neighborhood_parking"][neighborhood_id] = float(fiscal["neighborhood_parking"].get(neighborhood_id, 0.0)) + outbound
	return {"detailed": detailed, "fiscal": fiscal}


static func _build_hour(region, flow_profile, state, mode: int, hour: int) -> void:
	if region.is_large_scale:
		CompactTrafficCalculator.build_hour(region, flow_profile, state, mode, hour)
		return
	state.cached_hour = hour
	state.cached_mode = mode
	var layers: Dictionary = layers_for(region, state)
	if not state.layer_demand.has(hour):
		state.layer_demand[hour] = SimLayers.aggregate(layers, state.hourly_demand[hour])
	var grouped: Array = state.layer_demand[hour]
	var group_count: int = grouped.size()
	var representatives: PackedInt32Array = layers.gateways
	var fiscal_base: Dictionary = state.hourly_fiscal_base[hour]
	var fiscal: Dictionary = {}
	for area_id in fiscal_base["shopping"]:
		_credit(fiscal, area_id, "sales", float(fiscal_base["shopping"][area_id]) * region.jurisdictions[area_id].sales_tax_rate)
	for area_id in fiscal_base["city_parking"]:
		_credit(fiscal, area_id, "fee", float(fiscal_base["city_parking"][area_id]) * region.jurisdictions[area_id].parking_fee)
	for area_id in fiscal_base["neighborhood_parking"]:
		_credit(fiscal, area_id, "fee", float(fiscal_base["neighborhood_parking"][area_id]) * region.jurisdictions[area_id].parking_fee)
	state.cached_revenue = fiscal
	var volume := PackedVector2Array()
	volume.resize(region.road_links.size())
	var routes: Array = state.paths_by_mode.get(0, [])
	if routes.is_empty():
		var costs: PackedVector2Array = RoadGraph.free_flow_costs(region)
		for index in range(costs.size()):
			var link = region.road_links[index]
			var capacity: float = RoadGraph.capacity_per_lane(link.road_class) * link.lanes_per_direction
			costs[index] += Vector2(link.toll_forward, link.toll_reverse) * 0.3 + state.queues[index] * (60.0 / maxf(1.0, capacity))
		routes = RoadGraph.route_pairs(region, costs, [], true)["paths"]
		state.paths_by_mode[0] = routes
	for origin_group in range(group_count):
		for destination_group in range(group_count):
			var cars: float = grouped[origin_group][destination_group]
			if origin_group == destination_group or cars < 0.00001:
				continue
			for edge in routes[representatives[origin_group]][representatives[destination_group]]:
				var value: Vector2 = volume[edge.x]
				if edge.y == 0:
					value.x += cars
				else:
					value.y += cars
				volume[edge.x] = value
	_add_internal_group_load(region, layers, grouped, volume)
	state.cached_links = volume
	state.profile.hourly_volumes[hour] = volume.duplicate()


static func _add_internal_group_load(region, layers: Dictionary, grouped: Array, volume: PackedVector2Array) -> void:
	# A coarse city keeps its internal trips on the matrix diagonal. Estimate their
	# road use as two hops per trip spread by capacity over the city's own roads,
	# so local traffic counts against capacity without routing each pair.
	var count: int = grouped.size()
	var internal_capacity := PackedFloat32Array()
	internal_capacity.resize(count)
	var link_groups := PackedInt32Array()
	link_groups.resize(region.road_links.size())
	for index in range(region.road_links.size()):
		var link = region.road_links[index]
		link_groups[index] = SimLayers.coarse_group_for_link(region, layers, link.from_node_id, link.to_node_id)
		if link_groups[index] >= 0:
			internal_capacity[link_groups[index]] += RoadGraph.capacity_per_lane(link.road_class) * link.lanes_per_direction
	for index in range(region.road_links.size()):
		var group_id: int = link_groups[index]
		if group_id < 0 or internal_capacity[group_id] <= 0.0:
			continue
		var internal_cars: float = grouped[group_id][group_id]
		if internal_cars <= 0.0:
			continue
		var link = region.road_links[index]
		var capacity: float = RoadGraph.capacity_per_lane(link.road_class) * link.lanes_per_direction
		var direction_load: float = internal_cars * capacity / internal_capacity[group_id]
		volume[index] += Vector2(direction_load, direction_load)


static func _credit(fiscal: Dictionary, area_id: int, kind: String, amount: float) -> void:
	if amount <= 0.0:
		return
	if not fiscal.has(area_id):
		fiscal[area_id] = {"sales": 0.0, "fee": 0.0}
	fiscal[area_id][kind] += amount


static func _node_city(region, node_id: int) -> int:
	var node = region.road_nodes[node_id]
	return node.city_id if node.city_id >= 0 else region.neighborhoods[region.nearest_neighborhood_id(node.position_km)].city_id
