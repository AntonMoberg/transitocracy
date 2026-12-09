extends SceneTree
## G6 (docs/organic_growth_plan.md): street patterns by terrain and era,
## ribbon houses along country roads, automatic junction types.

const Setup = preload("res://scripts/simulation/region_setup.gd")
const Planner = preload("res://scripts/simulation/area_growth_planner.gd")
const Patterns = preload("res://scripts/simulation/street_patterns.gd")
const Policies = preload("res://scripts/simulation/growth_policies.gd")
const Junctions = preload("res://scripts/simulation/junction_types.gd")
const InfillTest = preload("res://tests/infill_growth_smoke.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")

const DAYS := 120

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var built: Dictionary = Setup.build(8752568, 0.1)
	var region = built.region
	region.dev_mode = true
	var city: int = region.start_city_id
	# Junction types.
	var counts: Dictionary = {}
	var classes: Array = Junctions.approaches(region)
	for index in range(region.road_nodes.size()):
		var control: String = Junctions.classify(region.road_nodes[index], classes[index])
		counts[control] = int(counts.get(control, 0)) + 1
	print("Junctions: %s" % str(counts))
	for control in [Junctions.PRIORITY, Junctions.STOP]:
		if int(counts.get(control, 0)) == 0:
			errors.append("No %s junctions in the region" % control)
	if int(counts.get(Junctions.SIGNALS, 0)) + int(counts.get(Junctions.ROUNDABOUT, 0)) == 0:
		errors.append("No arterial crossing got signals or a roundabout")
	# Patterns: the sites the town would grow next.
	InfillTest.frame_open_land(region, city, 0, 2.2)
	var sites: Array = Planner.proposals(region, [city])
	if sites.is_empty():
		return _finish(["No growth sites"])
	var seen: Dictionary = {}
	for site in sites:
		seen[site.layout.interior_style] = true
	print("Site patterns: %s" % str(seen.keys()))
	# Organic: corners bend, blocks stay valid, outline nodes stay put.
	var grid = sites[0].layout.copy()
	var organic = grid.copy()
	var fixed: Dictionary = {}
	for node_id in range(organic.nodes.size()):
		if not Geometry2D.is_point_in_polygon(organic.nodes[node_id], organic.polygon) or organic.arterial_nodes.has(node_id):
			fixed[node_id] = true
	Patterns.shape(organic, Patterns.ORGANIC, fixed, 7)
	# Inner corners bend; corners by the district's edge stay square, so
	# its streets meet the grid next door.
	var moved := 0
	var edge_moved := 0
	for node_id in range(organic.nodes.size()):
		var shift: float = organic.nodes[node_id].distance_to(grid.nodes[node_id])
		if shift > 0.002:
			moved += 1
		var edge_km := INF
		for index in range(grid.polygon.size()):
			edge_km = minf(edge_km, grid.nodes[node_id].distance_to(Geometry2D.get_closest_point_to_segment(grid.nodes[node_id], grid.polygon[index], grid.polygon[(index + 1) % grid.polygon.size()])))
		if edge_km < 0.01 and shift > 0.001:
			edge_moved += 1
	print("Organic: %d of %d corners bent, %d by the edge" % [moved, organic.nodes.size(), edge_moved])
	if moved < 3:
		errors.append("Organic streets barely bend (%d corners)" % moved)
	if edge_moved > 0:
		errors.append("%d corners by the district's edge moved" % edge_moved)
	for block in organic.blocks:
		if preload("res://scripts/simulation/street_layout_ops.gd").triangulate(block.polygon).is_empty():
			errors.append("An organic block is not a valid polygon")
			break
	# Loops: a low-density policy over the site gives a square grid with
	# cul-de-sacs (blocks keep the town's size), every block reachable.
	var center: Vector2 = sites[0].layout.bounds.get_center()
	var area: Dictionary = Policies.area_at(region, "Circle", center)
	area.polygon = PackedVector2Array([sites[0].layout.bounds.position, Vector2(sites[0].layout.bounds.end.x, sites[0].layout.bounds.position.y), sites[0].layout.bounds.end, Vector2(sites[0].layout.bounds.position.x, sites[0].layout.bounds.end.y)])
	Policies.add(region, "financial", area)
	var fine = Planner.make_layout(region, city, sites[0].piece).layout
	region.growth_policies.clear()
	Policies.add(region, "low_density", area)
	var looped = Planner.make_layout(region, city, sites[0].piece).layout
	print("Fine grid: %d blocks, %d closed streets; loops: %d blocks, %d closed streets" % [fine.blocks.size(), fine.closed_edges.size(), looped.blocks.size(), looped.closed_edges.size()])
	if fine.interior_style != Patterns.FINE_GRID or looped.interior_style != Patterns.LOOPS:
		errors.append("Policies did not set the pattern (%s, %s)" % [fine.interior_style, looped.interior_style])
	elif looped.closed_edges.size() <= fine.closed_edges.size():
		errors.append("Loops have no cul-de-sacs")
	elif Patterns._reachable_blocks(looped) < Patterns._reachable_blocks(fine) * looped.blocks.size() / fine.blocks.size() - 1:
		errors.append("A cul-de-sac cut off a block")
	region.growth_policies.clear()
	region.growth_policy_revision += 1
	# Ribbons: a growing town lines a country road with houses.
	var flow = built.flow
	var state = built.traffic_state
	for day in range(DAYS):
		var result: Dictionary = DayCalculator.advance_day(region, region.current_day_key + 1, flow, state)
		region = result.region
		flow = result.flow
		state = result.traffic_state
	var by_road: Dictionary = {}
	var complete := 0
	for n in region.neighborhoods:
		for b in n.buildings:
			if b.get("ribbon", false):
				by_road[b.link_id] = int(by_road.get(b.link_id, 0)) + 1
				if b.state == "Complete":
					complete += 1
	var longest := 0
	for link_id in by_road:
		longest = maxi(longest, by_road[link_id])
	print("Ribbons after %d days: %s (link: houses), %d complete" % [DAYS, str(by_road), complete])
	if longest < 4:
		errors.append("No road gained a row of houses (longest ribbon %d)" % longest)
	if complete == 0:
		errors.append("No ribbon house was finished")
	_finish(errors)


## Some inner corners of the looping layout moved off the fine grid's.
func _finish(found) -> void:
	if found.is_empty():
		print("Street patterns: PASS")
		quit(0)
		return
	for message in found:
		push_error(message)
	quit(1)
