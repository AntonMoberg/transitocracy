extends RefCounted
## Three linked simulation layers.
##
## - Inter-city layer: every city other than the focus is one group. Its trips
##   enter and leave the road network at the city's gateway (its first
##   neighborhood's road access). Trips that stay inside such a city are spread
##   over its own roads by capacity instead of being routed one by one.
## - City layer: the focus city (the one being viewed) routes every neighborhood
##   pair over its arterials and collectors.
## - Neighborhood layer: LocalStreetTraffic queues local streets per district.
##
## Detail follows what the player is looking at, never the game speed; speed only
## sets the time step. Totals are conserved: aggregating a neighborhood matrix into
## groups keeps every trip, so the State and Region views see the same demand.

const ALL_CITIES = -2 # route every neighborhood individually (reference runs, tests)
const NO_FOCUS = -1


## Groups for a focus city. Returns:
## group_of: neighborhood id -> group id
## gateways: group id -> representative neighborhood id
## group_city: group id -> city id
## coarse: group id -> 1 when the group is a whole city (trips inside it are not routed)
## city_group: city id -> its coarse group, or -1 when the city is detailed
static func build(region, focus_city_id: int) -> Dictionary:
	var group_of := PackedInt32Array()
	group_of.resize(region.neighborhoods.size())
	group_of.fill(-1)
	var gateways := PackedInt32Array()
	var group_city := PackedInt32Array()
	var coarse := PackedByteArray()
	var city_group := PackedInt32Array()
	city_group.resize(region.cities.size())
	city_group.fill(-1)
	for city in region.cities:
		var neighborhood_ids: Array = city["neighborhood_ids"]
		if neighborhood_ids.is_empty():
			continue
		var detailed: bool = focus_city_id == ALL_CITIES or city["id"] == focus_city_id
		if detailed:
			for neighborhood_id in neighborhood_ids:
				group_of[neighborhood_id] = gateways.size()
				gateways.append(neighborhood_id)
				group_city.append(city["id"])
				coarse.append(0)
		else:
			for neighborhood_id in neighborhood_ids:
				group_of[neighborhood_id] = gateways.size()
			city_group[city["id"]] = gateways.size()
			gateways.append(neighborhood_ids[0])
			group_city.append(city["id"])
			coarse.append(1)
	# Neighborhoods outside any city (should not happen) route on their own.
	for neighborhood_id in range(group_of.size()):
		if group_of[neighborhood_id] < 0:
			group_of[neighborhood_id] = gateways.size()
			gateways.append(neighborhood_id)
			group_city.append(region.neighborhoods[neighborhood_id].city_id)
			coarse.append(0)
	return {"focus": focus_city_id, "group_of": group_of, "gateways": gateways, "group_city": group_city, "coarse": coarse, "city_group": city_group}


## Sum a neighborhood matrix into the layer's groups; trips are conserved.
static func aggregate(layers: Dictionary, matrix: Array) -> Array[PackedFloat32Array]:
	var group_of: PackedInt32Array = layers.group_of
	var count: int = layers.gateways.size()
	var grouped: Array[PackedFloat32Array] = []
	for _index in range(count):
		var row := PackedFloat32Array()
		row.resize(count)
		grouped.append(row)
	for origin in range(matrix.size()):
		var row: PackedFloat32Array = matrix[origin]
		var grouped_row: PackedFloat32Array = grouped[group_of[origin]]
		for destination in range(row.size()):
			var value: float = row[destination]
			if value > 0.0:
				grouped_row[group_of[destination]] += value
		grouped[group_of[origin]] = grouped_row
	return grouped


## The coarse group whose internal roads a link belongs to, or -1 when the link
## joins two groups or lies in the detailed city.
static func coarse_group_for_link(region, layers: Dictionary, from_node_id: int, to_node_id: int) -> int:
	var from_group: int = _coarse_group_for_node(region, layers, from_node_id)
	if from_group < 0 or from_group != _coarse_group_for_node(region, layers, to_node_id):
		return -1
	return from_group


static func _coarse_group_for_node(region, layers: Dictionary, node_id: int) -> int:
	var node = region.road_nodes[node_id]
	var city_id: int = node.city_id if node.city_id >= 0 else region.neighborhoods[region.nearest_neighborhood_id(node.position_km)].city_id
	return layers.city_group[city_id] if city_id >= 0 and city_id < layers.city_group.size() else -1
