extends RefCounted
## "Who uses this": where the trips on one road or one transit line come from and
## go to, as desire lines between places.
##
## Roads: the morning peak's car trips whose route crosses the link, between the
## simulation's groups (neighborhoods of the city being viewed, whole cities
## elsewhere; see SimLayers). Lines: the day's riders by neighborhood pair, from
## the same mode choice that counts riders (TripChoices).

const MultiScaleTraffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const SimLayers = preload("res://scripts/simulation/sim_layers.gd")
const TripChoices = preload("res://scripts/simulation/trip_choices.gd")
const TransitNetwork = preload("res://scripts/simulation/transit_network.gd")

const PEAK_HOURS = [7, 8]
const MAX_PAIRS = 40


## {pairs: [{from, to (km), from_name, to_name, value}], total, title, unit} or {}
## when the road has no routed traffic (large worlds route by city, not link).
static func road_users(region, state, link_index: int) -> Dictionary:
	if region == null or state == null or region.is_large_scale or link_index < 0:
		return {}
	var routes: Array = state.paths_by_mode.get(0, [])
	if routes.is_empty():
		return {}
	var layers: Dictionary = MultiScaleTraffic.layers_for(region, state)
	var gateways: PackedInt32Array = layers.gateways
	var count: int = gateways.size()
	var demand: Array = []
	for hour in PEAK_HOURS:
		if not state.layer_demand.has(hour):
			if hour >= state.hourly_demand.size():
				continue
			state.layer_demand[hour] = SimLayers.aggregate(layers, state.hourly_demand[hour])
		demand.append(state.layer_demand[hour])
	if demand.is_empty():
		return {}
	var pairs: Array = []
	var total := 0.0
	for origin in range(count):
		var row: Array = routes[gateways[origin]]
		for destination in range(count):
			if origin == destination:
				continue
			var cars := 0.0
			for matrix in demand:
				cars += matrix[origin][destination]
			if cars < 0.05:
				continue
			for edge in row[gateways[destination]]:
				if edge.x == link_index:
					pairs.append([origin, destination, cars])
					total += cars
					break
	pairs.sort_custom(func(a, b): return a[2] > b[2])
	var result: Array = []
	for pair in pairs.slice(0, MAX_PAIRS):
		result.append({
			"from": _group_place(region, layers, pair[0]), "to": _group_place(region, layers, pair[1]),
			"from_name": _group_name(region, layers, pair[0]), "to_name": _group_name(region, layers, pair[1]),
			"value": pair[2],
		})
	return {"kind": "road", "pairs": result, "total": total, "title": "Who drives here (7–9 am)", "unit": "cars", "pair_count": pairs.size()}


## Riders of one line by neighborhood pair, today.
static func line_riders(region, flow_profile, line_id: int) -> Dictionary:
	var line: Dictionary = TransitNetwork.find_line(region, line_id)
	if line.is_empty() or flow_profile == null:
		return {}
	var choices: Dictionary = TripChoices.daily(region, flow_profile, null, TransitNetwork.line_cities(line), {}, line_id)
	var traced: Dictionary = choices.get("trace", {})
	var pairs: Array = []
	var total := 0.0
	for key in traced:
		pairs.append([key.x, key.y, traced[key]])
		total += traced[key]
	pairs.sort_custom(func(a, b): return a[2] > b[2])
	var result: Array = []
	for pair in pairs.slice(0, MAX_PAIRS):
		var origin = region.neighborhoods[pair[0]]
		var destination = region.neighborhoods[pair[1]]
		result.append({
			"from": origin.position_km, "to": destination.position_km,
			"from_name": origin.name, "to_name": destination.name, "value": pair[2],
		})
	return {"kind": "line", "line_id": line_id, "pairs": result, "total": total, "title": "Who rides %s (today)" % line.name, "unit": "riders", "color": Color(String(line.color)), "pair_count": pairs.size()}


## A few lines of text for an inspector: the biggest pairs and their share.
static func summary_text(trace: Dictionary, limit: int = 5) -> String:
	if trace.is_empty() or trace.pairs.is_empty():
		return ""
	var lines: Array = ["[b]%s[/b]" % trace.title]
	for pair in trace.pairs.slice(0, limit):
		lines.append("%s → %s  %d%%" % [pair.from_name, pair.to_name, roundi(100.0 * pair.value / maxf(0.001, trace.total))])
	if trace.pair_count > limit:
		lines.append("[color=#667d83]and %d more pairs[/color]" % (trace.pair_count - limit))
	return "\n".join(lines)


static func _group_place(region, layers: Dictionary, group: int) -> Vector2:
	if layers.coarse[group] == 1:
		return region.cities[layers.group_city[group]]["center_km"]
	return region.neighborhoods[layers.gateways[group]].position_km


static func _group_name(region, layers: Dictionary, group: int) -> String:
	if layers.coarse[group] == 1:
		return region.jurisdictions[region.city_jurisdiction_ids[layers.group_city[group]]].name
	return region.neighborhoods[layers.gateways[group]].name
