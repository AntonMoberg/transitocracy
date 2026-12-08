extends RefCounted

const RoadNodeData = preload("res://scripts/simulation/road_node_data.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const UrbanGraph = preload("res://scripts/simulation/urban_street_graph.gd")
const Planner = preload("res://scripts/simulation/terrain_route_planner.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const Topology = preload("res://scripts/simulation/road_topology.gd")


static func generate(region,progress=null) -> void:
	_build_city_streets(region,progress)
	_build_regional_roads(region,progress)


static func _build_city_streets(region,progress=null) -> void:
	region.road_geometry_revision += 1
	region.street_spatial_cache = {}
	region.road_nodes.clear()
	region.road_links.clear()
	region.road_projects.clear()
	region.neighborhood_gateway_node_ids.clear()
	region.city_hub_node_ids.clear()
	region.city_highway_access_node_ids.clear()
	region.city_route_node_ids.clear()
	region.neighborhood_development_connected.clear()
	region.neighborhood_spoke_link_ids.clear()
	region.next_road_link_id = 0
	region.next_road_project_id = 0
	for neighborhood in region.neighborhoods:
		var node = RoadNodeData.new()
		node.id = region.road_nodes.size()
		node.position_km = neighborhood.position_km
		node.kind = "Neighborhood"
		node.neighborhood_id = neighborhood.id
		node.city_id = neighborhood.city_id
		region.road_nodes.append(node)
		region.neighborhood_gateway_node_ids.append(node.id)
		region.neighborhood_spoke_link_ids.append(-1)
	for city in region.cities:
		var node = RoadNodeData.new()
		node.id = region.road_nodes.size()
		node.position_km = city["center_km"]
		node.kind = "City"
		node.city_id = city["id"]
		region.road_nodes.append(node)
		region.city_hub_node_ids.append(node.id)
		region.city_highway_access_node_ids.append(-1)
	if progress!=null: progress.report("Placing city streets",region)
	for city in region.cities:
		UrbanGraph.build_starting_city(region, city)


## Road nodes for districts generated after the road network (a town found
## later): each district gets its gateway node and its per-district records.
static func add_district_nodes(region, neighborhoods: Array) -> void:
	for neighborhood in neighborhoods:
		if neighborhood.id < region.neighborhood_gateway_node_ids.size():
			continue
		var node = RoadNodeData.new()
		node.id = region.road_nodes.size()
		node.position_km = neighborhood.position_km
		node.kind = "Neighborhood"
		node.neighborhood_id = neighborhood.id
		node.city_id = neighborhood.city_id
		region.road_nodes.append(node)
		region.neighborhood_gateway_node_ids.append(node.id)
		region.neighborhood_spoke_link_ids.append(-1)
		region.neighborhood_development_connected.append(0)
		region.neighborhood_accessible.append(0)
		region.accessibility.append(0.0)


## Streets of a town found after the world was generated.
static func build_city(region, city_id: int) -> void:
	region.road_geometry_revision += 1
	region.street_spatial_cache = {}
	UrbanGraph.build_starting_city(region, region.cities[city_id])
	region.street_spatial_cache = {}


## Join a town found after the world was generated to the road network: from
## its outward street ends, country roads to the nearest roads of up to two
## other towns. Returns the links added.
static func connect_city(region, city_id: int, max_connections: int = 2) -> Array:
	var planner = Planner.new(region)
	var degrees: Dictionary = {}
	var directions: Dictionary = {}
	for link in region.road_links:
		if link.road_class != Roads.ARTERIAL:
			continue
		for node_id in [link.from_node_id, link.to_node_id]:
			degrees[node_id] = int(degrees.get(node_id, 0)) + 1
		directions[link.from_node_id] = (link.points[0] - link.points[1]).normalized()
		directions[link.to_node_id] = (link.points[-1] - link.points[-2]).normalized()
	var own: Array[Dictionary] = []
	for node_id in degrees:
		var node = region.road_nodes[node_id]
		if node.city_id == city_id and int(degrees[node_id]) == 1:
			own.append({"point": node.position_km, "node": node_id, "tangent": directions[node_id]})
	if own.is_empty():
		own.append({"point": region.road_nodes[region.city_hub_node_ids[city_id]].position_km, "node": region.city_hub_node_ids[city_id], "tangent": Vector2.ZERO})
	# Targets: road nodes already joined to the start town's network (street
	# ends of other towns and country road nodes), never this town's own.
	var roots: Array[int] = [region.city_hub_node_ids[region.start_city_id if region.start_city_id >= 0 else region.starting_city_ids[0]]]
	var reachable: PackedByteArray = RoadGraph._nodes_connected_to(region, roots)
	var targets: Array[Dictionary] = []
	var seen: Dictionary = {}
	for link in region.road_links:
		if link.managed_neighborhood_id >= 0 or link.road_class == Roads.HIGHWAY:
			continue
		for node_id in [link.from_node_id, link.to_node_id]:
			var node = region.road_nodes[node_id]
			if seen.has(node_id) or node.city_id == city_id or node.is_urban_street or reachable[node_id] == 0:
				continue
			seen[node_id] = true
			targets.append({"point": node.position_km, "node": node_id, "tangent": directions.get(node_id, Vector2.ZERO) if int(degrees.get(node_id, 0)) == 1 else Vector2.ZERO, "group": node.city_id})
	var added: Array = []
	var used_groups: Dictionary = {}
	for _connection in range(max_connections):
		var options: Array[Dictionary] = []
		for site in own:
			for target in targets:
				if used_groups.has(target.group):
					continue
				var distance: float = site.point.distance_to(target.point)
				if distance < 0.3:
					continue
				var facing: float = site.tangent.dot((target.point - site.point).normalized()) if site.tangent != Vector2.ZERO else 0.0
				options.append({"site": site, "target": target, "score": distance * (1.25 - 0.25 * facing)})
		options.sort_custom(func(a, b): return a.score < b.score)
		# Try the best few: a far or blocked target falls back to the next.
		var tried: Dictionary = {}
		for option in options:
			if tried.size() >= 4:
				break
			if tried.has(option.target.group):
				continue
			tried[option.target.group] = true
			var length: float = option.site.point.distance_to(option.target.point)
			var alignment: Dictionary = planner.route(option.site.point, option.target.point, Roads.COLLECTOR, option.site.tangent, -option.target.tangent, false, length > 40.0)
			if alignment.is_empty():
				alignment = planner.route(option.site.point, option.target.point, Roads.COLLECTOR, Vector2.ZERO, Vector2.ZERO, true, length > 40.0)
			if alignment.is_empty():
				continue
			var link = _install(region, option.site.node, option.target.node, Roads.COLLECTOR, alignment)
			if link != null:
				added.append(link)
				used_groups[option.target.group] = true
				break
		if added.size() <= _connection:
			break
	for link in added:
		link.owner_jurisdiction_id = region.road_owner_for_points(link.points, link.road_class)
	region.road_geometry_revision += 1
	region.street_spatial_cache = {}
	return added


## Country roads: each town with streets, nearest to the start first, joins
## the network with roads to up to two towns already on it. The player builds
## everything else.
static func _build_regional_roads(region,progress=null) -> void:
	if progress!=null: progress.report("Connecting towns",region)
	var started: int = Time.get_ticks_msec()
	var start: int = region.start_city_id if region.start_city_id >= 0 else (region.starting_city_ids[0] if not region.starting_city_ids.is_empty() else -1)
	if start < 0:
		return
	var towns: Array[int] = []
	for city_id in region.starting_city_ids:
		if city_id != start:
			towns.append(city_id)
	var origin: Vector2 = region.cities[start].center_km
	towns.sort_custom(func(a, b): return region.cities[a].center_km.distance_to(origin) < region.cities[b].center_km.distance_to(origin))
	for city_id in towns:
		connect_city(region, city_id)
	for link in region.road_links:
		link.owner_jurisdiction_id = region.road_owner_for_points(link.points, link.road_class)
	region.street_spatial_cache = {}
	print("Country roads: %d towns in %d ms" % [towns.size(), Time.get_ticks_msec() - started])


static func _install(region, first: int, last: int, road_class: String, alignment: Dictionary):
	return _install_piece(region, first, last, road_class, alignment)


static func _install_piece(region, first: int, last: int, road_class: String, alignment: Dictionary):
	var link = Roads.new()
	link.id = region.next_road_link_id
	region.next_road_link_id += 1
	link.corridor_id = link.id
	link.from_node_id = first
	link.to_node_id = last
	link.road_class = road_class
	link.lanes_per_direction = 2 if road_class == Roads.HIGHWAY else 1
	link.points = alignment["points"]
	link.elevation_profile_m = alignment["elevations_m"]
	link.terrain_spans.assign(alignment["terrain_spans"])
	link.recalculate_length()
	link.owner_jurisdiction_id = region.road_owner_for_points(link.points, road_class)
	link.crossings = RoadPlanner._crossings_for_route(region, link.points, road_class, {})
	for crossing in link.crossings:
		crossing["above"] = road_class == Roads.HIGHWAY
	region.road_links.append(link)
	if road_class != Roads.HIGHWAY:
		RoadPlanner._connect_surface_crossings(region, link.corridor_id)
	return link
