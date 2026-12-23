extends RefCounted

const LinkStep = preload("res://scripts/cs/sim/LinkStep.cs")
const Trips = preload("res://scripts/cs/sim/Trips.cs")
const TripChoices = preload("res://scripts/simulation/trip_choices.gd")

const JunctionTypes = preload("res://scripts/simulation/junction_types.gd")
const JunctionDelays = preload("res://scripts/simulation/junction_delays.gd")
const State = preload("res://scripts/simulation/multiscale_traffic_state.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const RoadTrafficProfile = preload("res://scripts/simulation/road_traffic_profile.gd")
const FiscalCalculator = preload("res://scripts/simulation/fiscal_calculator.gd")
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
		state.last_speed_kmh[index] = Vector2.ONE * RoadGraph.link_speed_kmh(region, link)
	state.link_capacity_hr.resize(links)
	state.link_from_nodes.resize(links)
	state.link_to_nodes.resize(links)
	state.free_link_costs = RoadGraph.free_flow_costs(region)
	state.driving_costs = RoadGraph.driving_costs(region)
	for index in range(links):
		var link = region.road_links[index]
		state.link_capacity_hr[index] = RoadGraph.link_capacity(link)
		state.link_from_nodes[index] = link.from_node_id
		state.link_to_nodes[index] = link.to_node_id
	if previous_state != null and previous_state.link_ids == state.link_ids and previous_state.free_link_costs == state.free_link_costs and not previous_state.free_pair_times.is_empty():
		state.free_pair_times = previous_state.free_pair_times
		state.paths_by_mode = previous_state.paths_by_mode.duplicate()
		if previous_state.free_pair_times.size() != region.neighborhoods.size():
			if empty_district_only:
				state.free_pair_times = preload("res://scripts/simulation/trip_flow_calculator.gd").extend_matrix(previous_state.free_pair_times, region.neighborhoods.size(), 1000000.0)
				for i in range(previous_state.free_pair_times.size(), region.neighborhoods.size()):
					state.free_pair_times[i][i] = region.neighborhoods[i].access_minutes * 2.0
				for mode in state.paths_by_mode:
					state.paths_by_mode[mode] = state.paths_by_mode[mode].Extended(region.neighborhoods.size())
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
	_precompute_demand(region, flow_profile, state)
	state.first_recorded_bin = clampi(floori(float(unix_seconds % SECONDS_PER_DAY) / 900.0), 0, 95)
	state.next_bin = state.first_recorded_bin + 1
	state.profile.first_recorded_bin = state.first_recorded_bin
	state.profile.recorded_bin = state.next_bin
	LocalStreetTraffic.prepare(region, state, previous_state)
	return state


## Also when the player changes how a junction is controlled: waits follow at
## once, the routes people take from the next day.
static func _prepare_junctions(region, state) -> void:
	state.link_step = null
	state.junction_capacity_hr = JunctionTypes.capacities(region)
	state.junction_waits = JunctionDelays.survey(region)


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
		profile.hourly_volumes.append(empty.duplicate())
		profile.hourly_served.append(empty.duplicate())
		profile.hourly_link_times.append(free.duplicate())
		profile.hourly_pair_times.append(state.free_pair_times)
	for bin_index in range(96):
		profile.quarter_hour_queues.append(state.queues.duplicate())
		profile.quarter_hour_served.append(empty.duplicate())
		profile.quarter_hour_link_times.append(free.duplicate())
	return profile


## A new day's state worked out from earlier in the day takes the queues
## standing at its start from `live`, on its links and its local streets.
static func carry_queues(state, live) -> void:
	var by_id: Dictionary = {}
	for index in range(live.link_ids.size()):
		by_id[live.link_ids[index]] = live.queues[index]
	for index in range(state.link_ids.size()):
		state.queues[index] = by_id.get(state.link_ids[index], Vector2.ZERO)
	if state.profile != null:
		state.profile.initial_queues = state.queues.duplicate()
		state.profile.end_queues = state.queues.duplicate()
		for bin_index in range(state.profile.quarter_hour_queues.size()):
			state.profile.quarter_hour_queues[bin_index] = state.queues.duplicate()
	for key in state.local_districts:
		var old: Dictionary = live.local_districts.get(key, {})
		var record: Dictionary = state.local_districts[key]
		if old.is_empty() or old["queues"].size() != record["queues"].size():
			continue
		record["queues"] = old["queues"].duplicate()
		for field in ["entered", "discharged", "wait_minutes", "queued"]:
			if old.has(field):
				record[field] = old[field]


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
	fork.link_capacity_hr = state.link_capacity_hr
	fork.link_from_nodes = state.link_from_nodes
	fork.link_to_nodes = state.link_to_nodes
	fork.free_link_costs = state.free_link_costs
	fork.free_pair_times = state.free_pair_times
	fork.junction_capacity_hr = state.junction_capacity_hr
	fork.driving_costs = state.driving_costs
	fork.junction_waits = state.junction_waits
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
	state.link_step = null
	state.cached_hour = -1
	state.build_job = {}
	state.paths_by_mode.clear()


## Route the given city's neighborhoods individually (SimLayers.NO_FOCUS for none).
static func set_focus(state, city_id: int) -> void:
	if state.focus_city_id == city_id:
		return
	state.focus_city_id = city_id
	state.layers = {}
	state.layer_demand = {}
	state.cached_hour = -1
	state.build_job = {}


static func layers_for(region, state) -> Dictionary:
	if state.layers.is_empty() or state.layers.group_of.size() != region.neighborhoods.size():
		state.layers = SimLayers.build(region, state.focus_city_id)
		state.layer_demand = {}
	return state.layers


## A new time step keeps every queue where it is; only the cached hour is rebuilt.
static func change_mode(_region, _flow_profile, state, _old_step: int, new_step: int) -> void:
	state.cached_hour = -1
	state.build_job = {}
	state.cached_mode = -1
	state.estimated = new_step >= HOUR
## defer_finish leaves an hour's summary to finish_pending_hour (except at the
## end of the day), so the game can spread the work over frames between steps.
static func advance(region, flow_profile, state, target_seconds: int, mode: int, defer_finish: bool = false) -> void:
	_finish_pending_hour(region, state)
	var day_end: int = (state.day_key + 1) * SECONDS_PER_DAY
	while state.unix_seconds < mini(target_seconds, day_end):
		if not state.threaded and FiscalCalculator.apply_due_policies(region, state.unix_seconds):
			invalidate(state)
		var hour: int = (state.unix_seconds % SECONDS_PER_DAY) / 3600
		if state.cached_hour != hour or state.cached_mode != mode:
			_build_hour(region, flow_profile, state, mode, hour)
		var hour_end: int = state.day_key * SECONDS_PER_DAY + (hour + 1) * 3600
		var bin_end: int = ((state.unix_seconds / 900) + 1) * 900
		var quantum: int = 60 if mode == MINUTE else 900
		var step_end: int = mini(target_seconds, mini(day_end, mini(hour_end, mini(bin_end, state.unix_seconds + quantum))))
		if step_end <= state.unix_seconds:
			break
		_advance_links(region, flow_profile, state, hour, step_end - state.unix_seconds)
		state.unix_seconds = step_end
		state.next_bin = mini(96, (state.unix_seconds - state.day_key * SECONDS_PER_DAY) / 900 + 1)
		state.profile.recorded_bin = state.next_bin
		if state.unix_seconds == hour_end and defer_finish:
			state.pending_finish_hour = hour
		elif state.unix_seconds == hour_end:
			_finish_hour(region, state, hour)
	LocalStreetTraffic.advance_to(region, flow_profile, state, state.unix_seconds)


## Work the next step would otherwise do at an hour's edge, one piece per call
## so the game can run it in frames between steps: the last hour's summary, the
## new hour's link demand, then the local streets' new hour (within a budget).
## True if it did something.
static func prepare_step(region, flow_profile, state, mode: int, budget_usec: int = 3000) -> bool:
	var deadline: int = Time.get_ticks_usec() + budget_usec
	if state.pending_finish_hour >= 0:
		if _step_finish(region, state, state.pending_finish_hour, deadline):
			state.pending_finish_hour = -1
		return true
	var hour: int = (state.unix_seconds % SECONDS_PER_DAY) / 3600
	if state.cached_hour != hour or state.cached_mode != mode:
		_step_build(region, flow_profile, state, mode, hour, deadline)
		return true
	return LocalStreetTraffic.prepare_hour(region, flow_profile, state, budget_usec)


static func _finish_pending_hour(region, state) -> bool:
	if state.pending_finish_hour < 0:
		return false
	var hour: int = state.pending_finish_hour
	state.pending_finish_hour = -1
	_finish_hour(region, state, hour)
	return true


static func _advance_links(region, flow_profile, state, hour: int, duration: int) -> void:
	var fraction: float = float(duration) / 3600.0
	var bin_index: int = clampi((state.unix_seconds % SECONDS_PER_DAY) / 900, 0, 95)
	var link_step = _link_step(region, state, hour)
	# The step keeps what it returned; it is sent only what differs from that.
	# Packed arrays are shared, not copied on write, so what was sent is kept
	# as copies (native memory, no C# garbage) to compare with.
	var sent: Dictionary = state.link_step_sent
	var served_bin: PackedVector2Array = state.profile.quarter_hour_served[bin_index]
	var served_hour: PackedVector2Array = state.profile.hourly_served[hour]
	var time_bin: PackedVector2Array = state.profile.quarter_hour_link_times[bin_index]
	if sent.get("queues") != state.queues: link_step.SetQueues(state.queues)
	if sent.get("arriving") != state.cached_links: link_step.SetArriving(state.cached_links)
	if sent.get("last_served") != state.last_served: link_step.SetLastServed(state.last_served)
	if sent.get("served_bin") != served_bin: link_step.SetServedBin(served_bin)
	if sent.get("served_hour") != served_hour: link_step.SetServedHour(served_hour)
	if sent.get("time_bin") != time_bin: link_step.SetTimeBin(time_bin)
	link_step.Step(fraction)
	var queued: PackedVector2Array = link_step.Queues()
	state.queues = queued
	state.last_arrivals = link_step.Arrivals()
	state.last_served = link_step.Served()
	state.last_speed_kmh = link_step.Speed()
	state.served_cars += link_step.Cars()
	state.profile.hourly_peak_ratio[hour] = maxf(state.profile.hourly_peak_ratio[hour], link_step.Peak())
	state.profile.quarter_hour_queues[bin_index] = queued.duplicate()
	state.profile.quarter_hour_served[bin_index] = link_step.ServedBin()
	state.profile.quarter_hour_link_times[bin_index] = link_step.TimeBin()
	state.profile.hourly_served[hour] = link_step.ServedHour()
	state.link_step_sent = {"queues": queued.duplicate(), "arriving": state.cached_links.duplicate(), "last_served": state.last_served.duplicate(), "served_bin": state.profile.quarter_hour_served[bin_index].duplicate(), "served_hour": state.profile.hourly_served[hour].duplicate(), "time_bin": state.profile.quarter_hour_link_times[bin_index].duplicate()}
	state.profile.end_queues = queued.duplicate()
	state.has_live_sample = true
	state.departed_trips += float(flow_profile.hourly_trips[hour]) * fraction
	var areas: PackedInt32Array = link_step.RevenueAreas()
	var money: PackedFloat64Array = link_step.RevenueMoney()
	for index in range(areas.size()):
		_earn(region, state, areas[index], 0.0, money[index])
	for area_id in state.cached_revenue:
		var cached: Dictionary = state.cached_revenue[area_id]
		_earn(region, state, int(area_id), float(cached.get("sales", 0.0)) * fraction, float(cached.get("fee", 0.0)) * fraction)


## The C# link step (LinkStep) set up for `hour`: the links' capacities,
## junctions and lengths, their tolls, and the congestion fees for entering a
## city where they apply this hour. Made again for a new hour, or when the
## junctions change (_prepare_junctions drops it).
static func _link_step(region, state, hour: int):
	if state.link_step != null and state.link_step.Hour == hour:
		return state.link_step
	var count: int = region.road_links.size()
	var length := PackedFloat32Array()
	var toll_forward := PackedFloat32Array()
	var toll_reverse := PackedFloat32Array()
	var toll_area := PackedInt32Array()
	var fee_forward := PackedFloat32Array()
	var fee_reverse := PackedFloat32Array()
	var fee_area_forward := PackedInt32Array()
	var fee_area_reverse := PackedInt32Array()
	var congestion_active := false
	for city_jurisdiction_id in region.city_jurisdiction_ids:
		var city_area = region.jurisdictions[city_jurisdiction_id]
		if city_area.congestion_fee != 0.0 and city_area.is_congestion_hour(hour):
			congestion_active = true
			break
	for link in region.road_links:
		length.append(link.length_km)
		toll_forward.append(link.toll_forward)
		toll_reverse.append(link.toll_reverse)
		toll_area.append(link.owner_jurisdiction_id)
		var forward_fee := 0.0
		var reverse_fee := 0.0
		var forward_area := -1
		var reverse_area := -1
		if congestion_active:
			var first_city: int = _node_city(region, link.from_node_id)
			var second_city: int = _node_city(region, link.to_node_id)
			if first_city != second_city:
				var forward_city = region.jurisdictions[region.city_jurisdiction_ids[second_city]]
				var reverse_city = region.jurisdictions[region.city_jurisdiction_ids[first_city]]
				if forward_city.is_congestion_hour(hour):
					forward_fee = forward_city.congestion_fee
					forward_area = region.city_jurisdiction_ids[second_city]
				if reverse_city.is_congestion_hour(hour):
					reverse_fee = reverse_city.congestion_fee
					reverse_area = region.city_jurisdiction_ids[first_city]
		fee_forward.append(forward_fee)
		fee_reverse.append(reverse_fee)
		fee_area_forward.append(forward_area)
		fee_area_reverse.append(reverse_area)
	var surveyed: Dictionary = state.junction_waits
	var step = LinkStep.new()
	state.link_step_sent = {}
	step.Setup({
		"hour": hour, "capacity": state.link_capacity_hr, "to": state.link_to_nodes, "from": state.link_from_nodes,
		"junction_capacity": state.junction_capacity_hr, "length": length, "driving": state.driving_costs,
		"usual": surveyed.usual, "rivals": surveyed.rivals, "places": surveyed.places, "fixed": surveyed.fixed,
		"toll_forward": toll_forward, "toll_reverse": toll_reverse, "toll_area": toll_area,
		"fee_forward": fee_forward, "fee_reverse": fee_reverse, "fee_area_forward": fee_area_forward, "fee_area_reverse": fee_area_reverse,
	})
	state.link_step = step
	return step


## Revenue to an area: credited at once, or kept for the game when stepped on
## a worker (credit_revenue).
static func _earn(region, state, area_id: int, sales: float, fees: float) -> void:
	if state.threaded:
		var had: Array = state.revenue_sink.get(area_id, [0.0, 0.0])
		state.revenue_sink[area_id] = [float(had[0]) + sales, float(had[1]) + fees]
		return
	var area = region.jurisdictions[area_id]
	area.daily_sales_revenue += sales
	area.daily_fee_revenue += fees


## Credits what a worker's steps earned (revenue_sink) to the areas.
static func credit_revenue(region, state) -> void:
	for area_id in state.revenue_sink:
		var earned: Array = state.revenue_sink[area_id]
		var area = region.jurisdictions[int(area_id)]
		area.daily_sales_revenue += float(earned[0])
		area.daily_fee_revenue += float(earned[1])
	state.revenue_sink = {}


static func _finish_hour(region, state, hour: int) -> void:
	_step_finish(region, state, hour, 1 << 62)


## The hour's summary in pieces until `deadline` (µs ticks): its link times,
## then the congestion factor between groups, a row at a time, then the pair
## times, a row at a time. True once done (the job is kept in the state).
static func _step_finish(region, state, hour: int, deadline: int) -> bool:
	var job: Dictionary = state.finish_job
	if job.is_empty() or int(job.hour) != hour:
		job = _begin_finish(region, state, hour)
		state.finish_job = job
	var layers: Dictionary = job.layers
	var group_count: int = layers.gateways.size()
	var representatives: PackedInt32Array = layers.gateways
	var routes = state.paths_by_mode.get(0)
	var time_sum: PackedVector2Array = job.time_sum
	var factors: Array = job.factors
	if factors.size() < group_count:
		# What queues and busy junctions add on the way between groups.
		var added: PackedFloat32Array = routes.Added(representatives, time_sum, state.free_link_costs) if routes != null else PackedFloat32Array()
		for source_group in range(group_count):
			var factor_row := PackedFloat32Array()
			factor_row.resize(group_count)
			for target_group in range(group_count):
				if source_group == target_group and job.internal_length[source_group] > 0.0:
					factor_row[target_group] = clampf(job.internal_ratio[source_group] / job.internal_length[source_group], 1.0, 4.0)
					continue
				var free_minutes: float = state.free_pair_times[representatives[source_group]][representatives[target_group]]
				var actual_minutes: float = free_minutes + (added[source_group * group_count + target_group] if not added.is_empty() else 0.0)
				factor_row[target_group] = clampf(actual_minutes / maxf(0.01, free_minutes), 1.0, 4.0)
			factors.append(factor_row)
		if Time.get_ticks_usec() > deadline:
			return false
	var pair_times: Array = job.pair_times
	var count: int = region.neighborhoods.size()
	while pair_times.size() < count:
		var origin: int = pair_times.size()
		var origin_factors: PackedFloat32Array = factors[layers.group_of[origin]]
		var free_row: PackedFloat32Array = state.free_pair_times[origin]
		var adjusted := PackedFloat32Array()
		adjusted.resize(count)
		for destination in range(count):
			adjusted[destination] = free_row[destination] * origin_factors[layers.group_of[destination]]
		pair_times.append(adjusted)
		if pair_times.size() % 16 == 0 and Time.get_ticks_usec() > deadline:
			return false
	state.profile.hourly_pair_times[hour] = pair_times
	state.finish_job = {}
	return true


static func _begin_finish(region, state, hour: int) -> Dictionary:
	var time_sum := PackedVector2Array()
	time_sum.resize(state.queues.size())
	for quarter in range(4):
		var row: PackedVector2Array = state.profile.quarter_hour_link_times[hour * 4 + quarter]
		for index in range(row.size()):
			time_sum[index] += row[index] * 0.25
	state.profile.hourly_link_times[hour] = time_sum
	var layers: Dictionary = layers_for(region, state)
	var group_count: int = layers.gateways.size()
	var internal_ratio := PackedFloat32Array()
	var internal_length := PackedFloat32Array()
	internal_ratio.resize(group_count)
	internal_length.resize(group_count)
	for index in range(region.road_links.size()):
		var link = region.road_links[index]
		var group: int = SimLayers.coarse_group_for_link(region, layers, link.from_node_id, link.to_node_id)
		if group < 0:
			continue
		var free_minutes: float = 0.5 * (state.free_link_costs[index].x + state.free_link_costs[index].y)
		internal_ratio[group] += link.length_km * 0.5 * (time_sum[index].x + time_sum[index].y) / maxf(0.01, free_minutes)
		internal_length[group] += link.length_km
	return {"hour": hour, "layers": layers, "time_sum": time_sum, "internal_ratio": internal_ratio, "internal_length": internal_length, "factors": [], "pair_times": []}


## Rebuild today's car demand after transit lines change, keeping queues and time.
static func refresh_demand(region, flow_profile, state) -> void:
	_precompute_demand(region, flow_profile, state)


static func _precompute_demand(region, flow_profile, state) -> void:
	step_demand_refresh(begin_demand_refresh(region, flow_profile), state, 24)


## refresh_demand in steps, so the frame of a change stays short: each
## step_demand_refresh builds some more hours, the old demand serving until
## all 24 are built and swapped in together. The job holds the region and
## flow it was begun for; begin again if either is replaced.
static func begin_demand_refresh(region, flow_profile) -> Dictionary:
	var results: Array = []
	results.resize(24)
	return {"region": region, "flow": flow_profile, "results": results, "next": 0, "day": _day_demand_inputs(region)}


## What every hour's demand shares: the car share of each pair's trips (the
## same all day: by distance, parking, transit and the drive), each
## neighbourhood's shopping spend, and the areas its visitors pay.
static func _day_demand_inputs(region) -> Dictionary:
	var service = TransitNetwork.service(region)
	var count: int = region.neighborhoods.size()
	var positions := PackedVector2Array()
	var spend := PackedFloat32Array()
	var county := PackedInt32Array()
	var city := PackedInt32Array()
	var district := PackedInt32Array()
	for origin in range(count):
		var neighborhood = region.neighborhoods[origin]
		positions.append(neighborhood.position_km)
		spend.append(FiscalCalculator.shopping_spend(region, origin))
		county.append(region.jurisdiction_for_neighborhood(origin, "County").id)
		city.append(region.city_jurisdiction_ids[neighborhood.city_id])
		district.append(neighborhood.jurisdiction_id)
	var lines: Array = TripChoices.line_table(region, service).minutes
	var trips = Trips.new()
	trips.SetDay(trips.CarShares(positions, ModeChoice.parking_fees_by_neighborhood(region), lines, region.travel_times), spend)
	return {"trips": trips, "county": county, "city": city, "district": district}


## Hours built in one step: one each for the worker threads used.
static func demand_step_hours(region) -> int:
	if region.neighborhoods.size() >= 32 and OS.get_processor_count() > 1:
		return mini(6, maxi(1, OS.get_processor_count() - 1))
	return 1


## Builds up to `hours` more hours of the job; true once all 24 are built
## and the new demand is in `state`.
static func step_demand_refresh(job: Dictionary, state, hours: int) -> bool:
	var region = job.region
	var flow_profile = job.flow
	var results: Array = job.results
	var first: int = int(job.next)
	var count: int = mini(24, first + maxi(1, hours)) - first
	for index in range(count):
		results[first + index] = _build_hour_demand(flow_profile, first + index, job.day)
	job.next = first + count
	if int(job.next) < 24:
		return false
	state.hourly_demand = []
	state.hourly_fiscal_base.clear()
	for result in results:
		state.hourly_demand.append(result["detailed"])
		state.hourly_fiscal_base.append(result["fiscal"])
	state.layer_demand = {}
	state.cached_hour = -1
	state.build_job = {}
	return true


## One hour's car demand and fiscal base; reads only (`service`: the transit
## service, TransitNetwork.service, looked up by the caller), so hours can be
## built on threads at once.
static func _build_hour_demand(flow_profile, hour: int, day: Dictionary) -> Dictionary:
	var result: Dictionary = day.trips.HourDemand(flow_profile.hourly_work_od[hour], flow_profile.hourly_shopping_od[hour], flow_profile.hourly_social_od[hour], flow_profile.hourly_work_outbound_od[hour], flow_profile.hourly_shopping_outbound_od[hour], flow_profile.hourly_social_outbound_od[hour], ModeChoice.WITH_VANS, Vector3(ModeChoice.PER_CAR_WORK, ModeChoice.PER_CAR_SHOPPING, ModeChoice.PER_CAR_SOCIAL))
	var detailed: Array[PackedFloat32Array] = []
	detailed.assign(result["detailed"])
	var fiscal: Dictionary = {"shopping": {}, "city_parking": {}, "neighborhood_parking": {}}
	var spent: PackedFloat32Array = result["spent"]
	var parked: PackedFloat32Array = result["parked"]
	for destination in range(spent.size()):
		if spent[destination] != 0.0:
			fiscal["shopping"][day.county[destination]] = float(fiscal["shopping"].get(day.county[destination], 0.0)) + spent[destination]
		if parked[destination] != 0.0:
			fiscal["city_parking"][day.city[destination]] = float(fiscal["city_parking"].get(day.city[destination], 0.0)) + parked[destination]
			fiscal["neighborhood_parking"][day.district[destination]] = float(fiscal["neighborhood_parking"].get(day.district[destination], 0.0)) + parked[destination]
	return {"detailed": detailed, "fiscal": fiscal}


static func _build_hour(region, flow_profile, state, mode: int, hour: int) -> void:
	_step_build(region, flow_profile, state, mode, hour, 1 << 62)


## The hour's link demand in pieces until `deadline` (µs ticks): its revenue
## and routes, then each origin group's routes loaded, a row at a time, then
## the groups' own streets. True once done and the hour is cached.
static func _step_build(region, flow_profile, state, mode: int, hour: int, deadline: int) -> bool:
	var job: Dictionary = state.build_job
	if job.is_empty() or int(job.hour) != hour or int(job.mode) != mode:
		job = _begin_build(region, state, mode, hour)
		state.build_job = job
	var grouped: Array = job.grouped
	if int(job.row) == 0:
		# Every group pair's cars along its route (in C#: one piece).
		job.volume = job.routes.Load(job.layers.gateways, grouped, job.volume, 0, grouped.size())
		job.row = 1
		if Time.get_ticks_usec() > deadline:
			return false
	var volume: PackedVector2Array = job.volume
	_add_internal_group_load(region, job.layers, grouped, volume)
	state.cached_revenue = job.revenue
	state.cached_links = volume
	state.profile.hourly_volumes[hour] = volume.duplicate()
	state.cached_hour = hour
	state.cached_mode = mode
	state.build_job = {}
	return true


static func _begin_build(region, state, mode: int, hour: int) -> Dictionary:
	var layers: Dictionary = layers_for(region, state)
	if not state.layer_demand.has(hour):
		state.layer_demand[hour] = SimLayers.aggregate(layers, state.hourly_demand[hour])
	var fiscal_base: Dictionary = state.hourly_fiscal_base[hour]
	var fiscal: Dictionary = {}
	for area_id in fiscal_base["shopping"]:
		_credit(fiscal, area_id, "sales", float(fiscal_base["shopping"][area_id]) * region.jurisdictions[area_id].sales_tax_rate)
	for area_id in fiscal_base["city_parking"]:
		_credit(fiscal, area_id, "fee", float(fiscal_base["city_parking"][area_id]) * region.jurisdictions[area_id].parking_fee)
	for area_id in fiscal_base["neighborhood_parking"]:
		_credit(fiscal, area_id, "fee", float(fiscal_base["neighborhood_parking"][area_id]) * region.jurisdictions[area_id].parking_fee)
	var volume := PackedVector2Array()
	volume.resize(region.road_links.size())
	var routes = state.paths_by_mode.get(0)
	if routes == null:
		var costs: PackedVector2Array = RoadGraph.free_flow_costs(region)
		for index in range(costs.size()):
			var link = region.road_links[index]
			var capacity: float = RoadGraph.link_capacity(link)
			costs[index] += Vector2(link.toll_forward, link.toll_reverse) * 0.3 + state.queues[index] * (60.0 / maxf(1.0, capacity))
		routes = RoadGraph.route_pairs(region, costs, [], true)["paths"]
		state.paths_by_mode[0] = routes
	return {"hour": hour, "mode": mode, "layers": layers, "grouped": state.layer_demand[hour], "revenue": fiscal, "routes": routes, "volume": volume, "row": 0}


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
			internal_capacity[link_groups[index]] += RoadGraph.link_capacity(link)
	for index in range(region.road_links.size()):
		var group_id: int = link_groups[index]
		if group_id < 0 or internal_capacity[group_id] <= 0.0:
			continue
		var internal_cars: float = grouped[group_id][group_id]
		if internal_cars <= 0.0:
			continue
		var link = region.road_links[index]
		var capacity: float = RoadGraph.link_capacity(link)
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
