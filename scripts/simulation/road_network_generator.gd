extends RefCounted

const RoadNodeData = preload("res://scripts/simulation/road_node_data.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")


## Towns stand on their own: no roads join them (the player builds those).
static func generate(region,progress=null) -> void:
	_build_city_streets(region,progress)


static func _build_city_streets(region,progress=null) -> void:
	region.road_geometry_revision += 1
	region.street_spatial_cache = {}
	region.road_nodes.clear()
	region.road_links.clear()
	region.road_projects.clear()
	region.neighborhood_gateway_node_ids.clear()
	region.city_hub_node_ids.clear()
	region.neighborhood_development_connected.clear()
	region.neighborhood_spoke_link_ids.clear()
	region.next_road_link_id = 0
	region.next_road_project_id = 0
	add_place_nodes(region, 0, 0)
	if progress!=null: progress.report("Founding towns",region)
	for city_id in region.starting_city_ids:
		load("res://scripts/world/town_founding.gd").found(region, city_id)


## Gateway nodes for districts and hub nodes for towns from the given ids on
## (the world grows on join: new provinces add town sites and districts).
static func add_place_nodes(region, first_neighborhood: int, first_city: int) -> void:
	for neighborhood_id in range(first_neighborhood, region.neighborhoods.size()):
		var neighborhood = region.neighborhoods[neighborhood_id]
		var node = RoadNodeData.new()
		node.id = region.road_nodes.size()
		node.position_km = neighborhood.position_km
		node.kind = "Neighborhood"
		node.neighborhood_id = neighborhood.id
		node.city_id = neighborhood.city_id
		region.road_nodes.append(node)
		region.neighborhood_gateway_node_ids.append(node.id)
		region.neighborhood_spoke_link_ids.append(-1)
	for city_id in range(first_city, region.cities.size()):
		var city: Dictionary = region.cities[city_id]
		var node = RoadNodeData.new()
		node.id = region.road_nodes.size()
		node.position_km = city["center_km"]
		node.kind = "City"
		node.city_id = city["id"]
		region.road_nodes.append(node)
		region.city_hub_node_ids.append(node.id)


## Found a town discovered after the world was generated: its frame of
## arterials and its founding districts (scripts/world/town_founding.gd).
static func build_city(region, city_id: int) -> Array:
	var districts: Array = load("res://scripts/world/town_founding.gd").found(region, city_id)
	region.street_spatial_cache = {}
	return districts
