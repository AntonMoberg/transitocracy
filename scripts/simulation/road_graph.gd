extends RefCounted

const RoadLinkData = preload("res://scripts/simulation/road_link_data.gd")
const CrossSection = preload("res://scripts/simulation/street_cross_section.gd")
const Routing = preload("res://scripts/cs/sim/Routing.cs")
const LOCAL_ACCESS_MINUTES = 5.0
const FREE_SPEEDS_KMH = {RoadLinkData.HIGHWAY: 90.0, RoadLinkData.ARTERIAL: 50.0, RoadLinkData.COLLECTOR: 50.0, RoadLinkData.LOCAL: 20.0}
const CAPACITY_PER_LANE = {RoadLinkData.HIGHWAY: 1800.0, RoadLinkData.ARTERIAL: 900.0, RoadLinkData.COLLECTOR: 600.0, RoadLinkData.LOCAL: 300.0}


## Speeds within a town between junctions; waits at those are JunctionDelays'.
const TOWN_SPEEDS_KMH = {RoadLinkData.ARTERIAL: 35.0, RoadLinkData.COLLECTOR: 28.0}


## A road's speed without queues or stops: slower where both its ends lie in one town.
## A road without car lanes (a transit-only section) counts as this many
## lanes for capacity, and cars crawl on it, so routes keep off it.
const TRANSIT_ONLY_LANES := 0.001
const TRANSIT_ONLY_KMH := 1.0


static func link_speed_kmh(region, link) -> float:
	if link.lanes_per_direction <= 0:
		return TRANSIT_ONLY_KMH
	if link.from_node_id < 0 or link.to_node_id < 0 or maxi(link.from_node_id, link.to_node_id) >= region.road_nodes.size():
		return free_speed_kmh(link.road_class)
	var city_id: int = region.road_nodes[link.from_node_id].city_id
	if city_id >= 0 and region.road_nodes[link.to_node_id].city_id == city_id:
		return TOWN_SPEEDS_KMH.get(link.road_class, free_speed_kmh(link.road_class))
	return free_speed_kmh(link.road_class)


static func free_speed_kmh(road_class: String) -> float:
	return FREE_SPEEDS_KMH.get(road_class, 50.0)


static func capacity_per_lane(road_class: String) -> float:
	return CAPACITY_PER_LANE.get(road_class, 900.0)


## Cars an hour each way a road carries: its car lanes alone (bus lanes,
## tram tracks and parking carry none; StreetCrossSection). A road without
## car lanes keeps a trickle, so congestion maths stays finite.
static func link_capacity(link) -> float:
	var lanes: int = link.lanes_per_direction
	if not link.treatments.is_empty(): # a road diet takes car lanes
		lanes = mini(lanes, CrossSection.car_lanes(CrossSection.link_section(link)))
	return capacity_per_lane(link.road_class) * maxf(float(lanes), TRANSIT_ONLY_LANES)


# Costs stay per link: one (forward, reverse) minute pair for each whole road.
# Sub-edge fractions of junction chains scale these inside the tree search,
# so congestion-weighted cost arrays keep working unchanged. Waits at signs and
# lights are in, as long as they are in usual traffic.
static func free_flow_costs(region) -> PackedVector2Array:
	var costs: PackedVector2Array = driving_costs(region)
	var waits: PackedVector2Array = load("res://scripts/simulation/junction_delays.gd").usual(region)
	for index in range(costs.size()):
		costs[index] += waits[index]
	return costs


## Minutes to drive each link without a stop.
static func driving_costs(region) -> PackedVector2Array:
	var costs := PackedVector2Array()
	for link in region.road_links:
		var minutes: float = link.length_km * 60.0 / link_speed_kmh(region, link)
		costs.append(Vector2(minutes, minutes))
	return costs


static func link_index(region, link_id: int) -> int:
	var cached_index: int = region.street_spatial_cache.get("id_indices", {}).get(link_id, -1)
	if cached_index >= 0 and cached_index < region.road_links.size() and region.road_links[cached_index].id == link_id:
		return cached_index
	for index in range(region.road_links.size()):
		if region.road_links[index].id == link_id:
			return index
	return -1


# The routing view. A road is one edge between its endpoint junctions; a link
# with interior junctions contributes a chain of sub-edges (endpoint ->
# junctions -> endpoint) instead of being split. Every neighbor entry is
# Vector2i(edge_index, direction) where direction 0 traverses edge_from ->
# edge_to. edge_link maps each edge back to its parent link for costs, tolls
# and volumes; edge_fraction is the sub-edge's share of the parent's cost.
static func edge_view(region) -> Dictionary:
	var neighbors: Array = []
	neighbors.resize(region.road_nodes.size())
	for node_id in range(neighbors.size()):
		neighbors[node_id] = []
	var edge_from := PackedInt32Array()
	var edge_to := PackedInt32Array()
	var edge_link := PackedInt32Array()
	var edge_fraction := PackedFloat32Array()
	for index in range(region.road_links.size()):
		var link = region.road_links[index]
		var chain: Array[int] = [link.from_node_id]
		var stations: Array[float] = [0.0]
		var junctions: Array[Dictionary] = link.junctions
		var length: float = maxf(link.length_km, 0.0001)
		for junction in junctions:
			chain.append(int(junction["node_id"]))
			stations.append(clampf(float(junction["station_km"]), 0.0, length))
		chain.append(link.to_node_id)
		stations.append(length)
		for chain_index in range(chain.size() - 1):
			var from_id: int = chain[chain_index]
			var to_id: int = chain[chain_index + 1]
			if from_id == to_id:
				continue
			var edge_index: int = edge_from.size()
			edge_from.append(from_id)
			edge_to.append(to_id)
			edge_link.append(index)
			edge_fraction.append((stations[chain_index + 1] - stations[chain_index]) / length)
			neighbors[from_id].append(Vector2i(edge_index, 0))
			neighbors[to_id].append(Vector2i(edge_index, 1))
	return {"neighbors": neighbors, "edge_from": edge_from, "edge_to": edge_to, "edge_link": edge_link, "edge_fraction": edge_fraction}


static func adjacency(region) -> Dictionary:
	return edge_view(region)


static func neighborhoods_connected_to_start(region) -> PackedByteArray:
	var visited: PackedByteArray = nodes_connected_to_start(region)
	var connected := PackedByteArray()
	connected.resize(region.neighborhoods.size())
	for neighborhood_id in range(connected.size()):
		connected[neighborhood_id] = visited[region.neighborhood_gateway_node_ids[neighborhood_id]]
		for node_id in region.neighborhoods[neighborhood_id].access_node_ids:
			connected[neighborhood_id] = maxi(connected[neighborhood_id], visited[node_id])
	return connected


static func nodes_connected_to_start(region) -> PackedByteArray:
	var roots: Array[int] = []
	for city_id in region.starting_city_ids:
		roots.append(region.city_hub_node_ids[city_id])
	return _nodes_connected_to(region, roots)


static func _nodes_connected_to(region, roots: Array[int]) -> PackedByteArray:
	var view: Dictionary = adjacency(region)
	var neighbors: Array = view["neighbors"]
	var edge_from: PackedInt32Array = view["edge_from"]
	var edge_to: PackedInt32Array = view["edge_to"]
	var visited := PackedByteArray()
	visited.resize(region.road_nodes.size())
	var queue := PackedInt32Array()
	for hub_node_id in roots:
		if visited[hub_node_id] == 0:
			visited[hub_node_id] = 1
			queue.append(hub_node_id)
	var cursor := 0
	while cursor < queue.size():
		var node_id: int = queue[cursor]
		cursor += 1
		for edge in neighbors[node_id]:
			var next_id: int = edge_to[edge.x] if edge.y == 0 else edge_from[edge.x]
			if visited[next_id] == 0:
				visited[next_id] = 1
				queue.append(next_id)
	return visited


## Times between every pair of neighbourhoods by `costs` (minutes per link and
## direction), with their own access minutes, and with include_paths the
## routes (a RouteTable: link << 1 | direction per step). The search runs in
## C# (Routing.Pairs). `adjacent_links`: a routing_net to reuse, else built.
static func route_pairs(region, costs: PackedVector2Array, adjacent_links = [], include_paths: bool = true, _parallel_sources: bool = true) -> Dictionary:
	var net: Dictionary = adjacent_links if typeof(adjacent_links) == TYPE_DICTIONARY and adjacent_links.has("access_start") else routing_net(region)
	var access := PackedFloat32Array()
	access.resize(region.neighborhoods.size())
	for index in range(access.size()):
		access[index] = region.neighborhoods[index].access_minutes
	var result: Dictionary = Routing.new().Pairs(net, costs, access, include_paths)
	var times: Array[PackedFloat32Array] = []
	times.assign(result["times"])
	return {"times": times, "paths": result["routes"]}


## The road view Routing.Pairs searches: edge_view, the node count, and each
## neighbourhood's access junctions, gateway and whether it has streets.
static func routing_net(region) -> Dictionary:
	var net: Dictionary = edge_view(region)
	net.erase("neighbors")
	net["node_count"] = region.road_nodes.size()
	var access_start := PackedInt32Array([0])
	var access := PackedInt32Array()
	var has_layout := PackedByteArray()
	for neighborhood in region.neighborhoods:
		for node_id in neighborhood.access_node_ids:
			access.append(node_id)
		access_start.append(access.size())
		has_layout.append(1 if neighborhood.street_layout != null else 0)
	net["access_start"] = access_start
	net["access"] = access
	net["gateways"] = PackedInt32Array(region.neighborhood_gateway_node_ids)
	net["has_layout"] = has_layout
	return net
