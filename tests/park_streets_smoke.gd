extends SceneTree
const Streets = preload("res://scripts/simulation/park_streets.gd")
const Parks = preload("res://scripts/simulation/municipal_parks.gd")
const Ops = preload("res://scripts/simulation/street_layout_ops.gd")
const Layout = preload("res://scripts/simulation/street_layout.gd")
const Region = preload("res://scripts/simulation/region_data.gd")
const Neighborhood = preload("res://scripts/simulation/neighborhood_data.gd")
const Jurisdiction = preload("res://scripts/simulation/jurisdiction_data.gd")
const Plan = preload("res://scripts/simulation/development_plan.gd")
const Water = preload("res://scripts/simulation/water_exclusions.gd")
const Snapshot = preload("res://scripts/simulation/region_snapshot.gd")
var errors: Array[String] = []

func _initialize() -> void:
	var region = Region.new()
	var city = Jurisdiction.new()
	city.id = 0; city.kind = "City"; city.treasury = 1000000000
	region.jurisdictions.append(city); region.city_jurisdiction_ids.append(0)
	var n = Neighborhood.new()
	n.id = 0; n.city_id = 0; n.initially_developed = true
	n.zone_shares = {"Residential":100,"Commercial":0,"Office":0,"Mixed":0,"Industry":0}
	n.zone_density = {"Residential":0,"Commercial":0,"Office":0,"Mixed":0,"Industry":0}
	n.character_profile = "Fine grain"
	n.street_layout = _grid()
	n.development_plan = Plan.new(); n.development_plan.completed_phase = 3
	region.neighborhoods.append(n)
	var before = Snapshot.copy_region(region)
	var selection: Array = []
	for y in range(1, 3):
		for x in range(1, 5): selection.append(Vector2i(0, y * 6 + x))
	var old_upkeep: float = n.street_layout.local_upkeep(3)
	var old_cost: int = n.street_layout.total_cost()
	var packet := Parks.preview(region, selection)
	_check(packet.ok and packet.streets_closed == 8, "Eight interior local segments should retire, leaving the through collector")
	_check(packet.road_upkeep_delta < 0, "Retired streets must stop incurring upkeep")
	_check(Parks.commit(region, packet).ok, "Multi-block park creation failed")
	_check(n.street_layout.closed_edges.size() == 8, "Park kept its interior grid")
	_check(before.neighborhoods[0].street_layout.closed_edges.is_empty(), "Retiring park streets changed a worker snapshot")
	_check(is_equal_approx(n.street_layout.local_upkeep(3), old_upkeep + packet.road_upkeep_delta), "Street retirement upkeep differs from preview")
	for id in n.street_layout.closed_edges:
		_check(n.street_layout.classes[id] == "Local", "Park retired a collector")
	var unchanged := Streets.plan_region(region, [0])[0]
	_check(unchanged.close.is_empty() and unchanged.reopen.is_empty(), "Reconciling the same park changed its streets again")
	# Some local connectors live in the global routing graph, without every
	# local vertex recorded as a portal. Their geometry must stay visible/open.
	var retired_id: int = n.street_layout.closed_edges.keys()[0]
	var retired_edge: Vector2 = n.street_layout.edges[retired_id]
	for local_id in [int(retired_edge.x), int(retired_edge.y)]:
		var node = preload("res://scripts/simulation/road_node_data.gd").new()
		node.id = region.road_nodes.size(); node.position_km = n.street_layout.nodes[local_id]
		region.road_nodes.append(node)
	var connector = preload("res://scripts/simulation/road_link_data.gd").new()
	connector.road_class = "Local"; connector.from_node_id = 0; connector.to_node_id = 1
	connector.points = PackedVector2Array([region.road_nodes[0].position_km, region.road_nodes[1].position_km])
	region.road_links.append(connector)
	_check(Streets.plan_region(region, [0])[0].reopen.has(retired_id), "Park hid a simulated local connector")
	region.road_links.clear(); region.road_nodes.clear()
	var remove := Parks.preview(region, selection, true)
	_check(remove.streets_reopened == 8 and remove.streets_closed == 0, "Returning the park to zoning should restore its original streets")
	_check(Parks.commit(region, remove).ok, "Park removal failed")
	_check(n.street_layout.closed_edges.is_empty() and n.street_layout.total_cost() == old_cost and is_equal_approx(n.street_layout.local_upkeep(3), old_upkeep), "Park removal lost street geometry or budget accounting")
	_access_route()
	_cross_district()
	_reserved_street()
	print("Continuous parks: interior streets retire; perimeter, collectors, external access, water closures and district seams remain correct: ", "PASS" if errors.is_empty() else errors)
	quit(0 if errors.is_empty() else 1)

func _grid():
	var layout = Layout.new()
	layout.city_id = 0; layout.bounds = Rect2(0, 0, .6, .4)
	layout.polygon = Water.rectangle(layout.bounds)
	for y in range(5):
		for x in range(7): layout.nodes.append(Vector2(x, y) * .1)
	for y in range(5):
		for x in range(6): Ops._append_edge(layout, y * 7 + x, y * 7 + x + 1, "Collector" if y == 0 else "Local", 2)
	for x in range(7):
		for y in range(4): Ops._append_edge(layout, y * 7 + x, (y + 1) * 7 + x, "Collector" if x == 3 else "Local", 2)
	for y in range(4):
		for x in range(6):
			Ops._append_block_polygon(layout, Water.rectangle(Rect2(x * .1, y * .1, .1, .1)), PackedInt32Array([y * 7 + x, y * 7 + x + 1, (y + 1) * 7 + x, (y + 1) * 7 + x + 1]), 2, y * 6 + x, false, false)
	return layout

func _access_route() -> void:
	var layout = Layout.new()
	for x in range(5): layout.nodes.append(Vector2(x * .1, .1))
	layout.nodes.append(Vector2(.1, .05))
	for x in range(4): Ops._append_edge(layout, x, x + 1, "Local", 2)
	Ops._append_edge(layout, 1, 5, "Local", 2)
	layout.arterial_nodes.append(0)
	Ops._append_block_polygon(layout, Water.rectangle(Rect2(0, 0, .3, .1)), PackedInt32Array([0]), 2, 1, true, false)
	Ops._append_block_polygon(layout, Water.rectangle(Rect2(0, .1, .3, .1)), PackedInt32Array([0]), 2, 2, true, false)
	for block in layout.blocks: block["park_kind"] = "Municipal"
	Ops._append_block_polygon(layout, Water.rectangle(Rect2(.3, 0, .1, .2)), PackedInt32Array([3, 4]), 2, 3, false, false)
	var change := Streets.plan(layout, Streets.index_blocks([layout], [3]))
	_check(change.close == PackedInt32Array([4]), "Park must retain the only access route to a developed block")
	layout.closed_edges[4] = true
	change = Streets.plan(layout, Streets.index_blocks([layout], [3]))
	Streets.apply_layout(layout, change)
	_check(layout.closed_edges[4] is bool and layout.closed_edges[4], "Park reconciliation reopened an unrelated water closure")

func _cross_district() -> void:
	var layouts: Array = []
	for side in range(2):
		var layout = Layout.new()
		layout.nodes = PackedVector2Array([Vector2(.1, 0), Vector2(.1, .1)])
		Ops._append_edge(layout, 0, 1, "Local", 2)
		Ops._append_block_polygon(layout, Water.rectangle(Rect2(side * .1, 0, .1, .1)), PackedInt32Array([0, 1]), 2, side, true, false)
		layout.blocks[0]["park_kind"] = "Municipal"
		layouts.append(layout)
	var index := Streets.index_blocks(layouts, [3, 3])
	for layout in layouts:
		_check(Streets.plan(layout, index).close == PackedInt32Array([0]), "Both copies of a park street along a district seam should retire")

func _reserved_street() -> void:
	var n = Neighborhood.new()
	n.street_layout = _grid()
	for block in n.street_layout.blocks: block.park = true; block["park_kind"] = "Municipal"
	Streets.apply_layout(n.street_layout, Streets.plan(n.street_layout, Streets.index_blocks([n.street_layout], [3])))
	var id: int = n.street_layout.closed_edges.keys()[0]
	var edge: Vector2 = n.street_layout.edges[id]
	var center: Vector2 = (n.street_layout.nodes[int(edge.x)] + n.street_layout.nodes[int(edge.y)]) * .5
	var masks: Array[PackedVector2Array] = [Water.rectangle(Rect2(center - Vector2.ONE * .005, Vector2.ONE * .01))]
	preload("res://scripts/simulation/road_land.gd")._demolish_blocks(n, PackedInt32Array([0]), masks)
	for block in n.street_layout.blocks: block.park = false; block["park_kind"] = ""
	Streets.apply_layout(n.street_layout, Streets.plan(n.street_layout, Streets.index_blocks([n.street_layout], [3])))
	_check(n.street_layout.closed_edges.has(id), "Park removal reopened a street occupied by a later road reservation")

func _check(ok: bool, message: String) -> void:
	if not ok: errors.append(message); push_error(message)
