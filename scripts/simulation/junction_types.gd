extends RefCounted
## Who goes first at a junction. Unless the player chose (RegionData's
## junction_controls, set with the Signs & lights tool), the control follows from
## the streets that meet there and how built-up it is. The simulation, the
## animated cars, the signs and the road paint all use these rules.
## - Yield: a suburban street ends at another, and gives way.
## - Two-way stop: a minor street meets a bigger or longer one, which flows on.
## - All-way stop: collectors meet, or any streets smaller than an arterial
##   cross in the centre; first come, first served.
## - Signals: arterials cross. In between, where collectors cross one or (in
##   the centre) any street does, as far as they keep LIGHT_SPACING_KM from
##   other lights; the rest have stop signs.
## - Interchange: grade separated (built by the player).
## Each type lets a share of the approaches' capacity through: a stop sign leaves
## the main road alone and holds up the side road, lights share the junction,
## and all-way stops are slow. So lights pay off where busy roads cross.

const Roads = preload("res://scripts/simulation/road_link_data.gd")
const RoadGraph = preload("res://scripts/simulation/road_graph.gd")
const Topology = preload("res://scripts/simulation/road_topology.gd")

const NONE := ""
const YIELD := "Yield"
const STOP := "Two-way stop"
const ALL_STOP := "All-way stop"
const SIGNALS := "Signals"
const INTERCHANGE := "Interchange"
## Share of its capacity an approach gets through: [main road, side road].
const CAPACITY_SHARE := {NONE: [1.0, 1.0], YIELD: [1.0, 0.35], STOP: [1.0, 0.3], ALL_STOP: [0.5, 0.5], SIGNALS: [0.7, 0.7], INTERCHANGE: [1.0, 1.0]}
## What the player may choose.
const CHOICES := [SIGNALS, ALL_STOP, STOP, YIELD]
const MATCH_KM := 0.004 # a choice belongs to the junction this close to it
const DESCRIPTION := {
	YIELD: "The side street gives way; the main road flows on.",
	STOP: "The side street stops; the main road flows on.",
	ALL_STOP: "Everyone stops; first come, first served.",
	SIGNALS: "Traffic lights share the junction between the roads.",
	INTERCHANGE: "Grade-separated ramps.",
}
## A busway or tramway's arm at a junction (TrafficLanes calls a way that
## carries no cars so). Its end joining a street ranks below the street;
## where it crosses one (two of its arms) it goes first (rank_of).
const TRANSITWAY := "Transitway"
const RANK := {Roads.LOCAL: 0, Roads.COLLECTOR: 1, Roads.ARTERIAL: 2, Roads.HIGHWAY: 3, TRANSITWAY: -1}
const CROSSING_RANK := 4


## A street's rank at a junction where `classes` meet.
static func rank_of(road_class: String, classes: Array) -> int:
	if road_class == TRANSITWAY and classes.count(TRANSITWAY) >= 2:
		return CROSSING_RANK
	return int(RANK.get(road_class, 0))
## How busy the surroundings of a junction are, by the fabric (UrbanFabric) of
## the blocks at it: the centre, streets of flats and row houses, or suburbs.
enum {QUIET, BUILT_UP, CENTRE}
const FABRIC_LEVEL := {"Downtown": CENTRE, "Core": CENTRE, "Main street": CENTRE, "Shops": CENTRE, "Apartments": BUILT_UP, "Row houses": BUILT_UP, "Industry": BUILT_UP}
const BUSY_CELL_KM := 0.03
const LIGHT_SPACING_KM := 0.15


## Approach classes per node: {node_index: [road_class, ...]}. Interior
## junctions on a link count as two approaches of that link.
static func approaches(region) -> Array:
	var result: Array = []
	result.resize(region.road_nodes.size())
	for index in range(result.size()):
		result[index] = []
	for link in region.road_links:
		for node_id in [link.from_node_id, link.to_node_id]:
			if node_id >= 0 and node_id < result.size():
				result[node_id].append(link.road_class)
		for junction in link.junctions:
			var node_id: int = int(junction["node_id"])
			if node_id >= 0 and node_id < result.size():
				result[node_id].append(link.road_class)
				result[node_id].append(link.road_class)
	return result


## How busy it is where blocks have their corners (cells of BUSY_CELL_KM), in the
## given neighborhoods.
static func busy_cells(region, neighborhood_ids) -> Dictionary:
	var cells: Dictionary = {}
	for id in neighborhood_ids:
		var layout = region.neighborhoods[id].street_layout
		if layout == null:
			continue
		for block in layout.blocks:
			var level: int = FABRIC_LEVEL.get(block.get("fabric", ""), QUIET)
			if block.park or block.get("demolished", false) or level == QUIET:
				continue
			for point in block.polygon:
				var cell := Vector2i((point / BUSY_CELL_KM).floor())
				cells[cell] = maxi(level, cells.get(cell, QUIET))
	return cells


static func busy_at(cells: Dictionary, point_km: Vector2) -> int:
	var cell := Vector2i((point_km / BUSY_CELL_KM).floor())
	var result: int = QUIET
	for dx in range(-1, 2):
		for dy in range(-1, 2):
			result = maxi(result, cells.get(cell + Vector2i(dx, dy), QUIET))
	return result


## Which of the junctions that would have lights keep them: `wanted` holds
## [classes, distance from the town's centre, place in km]. Arterial crossings
## all do; then collectors' and then local streets', from the centre out, where
## no light is near.
static func space_lights(wanted: Array) -> Array[bool]:
	var order: Array = []
	var kept: Array[bool] = []
	for index in range(wanted.size()):
		var classes: Array = wanted[index][0]
		kept.append(false)
		order.append([0 if classes.count(Roads.ARTERIAL) >= 3 else 1 if classes.count(Roads.COLLECTOR) >= 2 else 2 if classes.has(Roads.COLLECTOR) else 3, snappedf(wanted[index][1], 0.01), index])
	order.sort()
	var cells: Dictionary = {}
	for entry in order:
		var point: Vector2 = wanted[entry[2]][2]
		var cell := Vector2i((point / LIGHT_SPACING_KM).floor())
		var near := false
		for dx in range(-1, 2):
			for dy in range(-1, 2):
				for other in cells.get(cell + Vector2i(dx, dy), []):
					near = near or point.distance_to(other) < LIGHT_SPACING_KM
		if near and entry[0] > 0:
			continue
		kept[entry[2]] = true
		if not cells.has(cell):
			cells[cell] = []
		cells[cell].append(point)
	return kept


## The control where streets of these classes meet (lights: before spacing).
static func control(classes: Array, level: int) -> String:
	var ways: int = classes.count(TRANSITWAY)
	if ways >= 2 and classes.size() > ways:
		# A busway or tramway across a street: lights where it crosses a main
		# road or another of its kind, else the street stops for it.
		return SIGNALS if classes.has(Roads.ARTERIAL) or ways >= 3 else STOP
	if ways > 0:
		# Its end joining a street: it waits as a side street would.
		classes = classes.map(func(one: String) -> String: return Roads.LOCAL if one == TRANSITWAY else one)
	var busy: bool = level == CENTRE
	var arms: int = classes.size()
	if arms < 3 or classes.has(Roads.HIGHWAY):
		return NONE
	var majors: int = classes.count(Roads.ARTERIAL)
	var collectors: int = classes.count(Roads.COLLECTOR)
	if majors >= 3 or (majors > 0 and arms >= 5):
		return SIGNALS
	if majors == 2:
		if collectors >= 2 or (busy and (collectors == 1 or arms == 4)):
			return SIGNALS
		return STOP
	if majors == 1 and collectors >= 2:
		return SIGNALS if busy else ALL_STOP
	if collectors + majors >= 3:
		return SIGNALS if busy and arms >= 4 else ALL_STOP
	if arms >= 5:
		return ALL_STOP
	if arms == 4 and busy and majors == 0:
		return ALL_STOP
	return YIELD if level == QUIET and majors == 0 and (arms == 3 or collectors == 0) else STOP


## The control of a junction that would have lights but stands too near others.
static func unlit(classes: Array) -> String:
	return STOP if classes.has(Roads.ARTERIAL) else ALL_STOP


## The player's choice at a place: {point, control, main} or {}. `main` is the
## direction of the road that goes first, zero for the automatic one.
static func choice_at(region, point_km: Vector2) -> Dictionary:
	for choice in region.junction_controls:
		if choice.point.distance_to(point_km) < MATCH_KM and CHOICES.has(choice.control):
			return choice
	return {}


## Set (or with an empty `control` clear) the control at a place. Returns the
## choices as they were, for undo.
static func choose(region, point_km: Vector2, control: String, main: Vector2 = Vector2.ZERO) -> Array:
	var before: Array = region.junction_controls
	var after: Array = before.filter(func(choice: Dictionary) -> bool: return choice.point.distance_to(point_km) >= MATCH_KM)
	if not control.is_empty():
		after.append({"point": point_km, "control": control, "main": main})
	restore(region, after)
	return before


static func restore(region, choices: Array) -> void:
	region.junction_controls = choices
	region.junction_control_revision += 1


## The control at every node of the road network.
static func all(region) -> PackedStringArray:
	var result := PackedStringArray()
	var arms: Array = approaches(region)
	var cells: Dictionary = busy_cells(region, range(region.neighborhoods.size()))
	var wanted: Array = []
	var lit := PackedInt32Array()
	for index in range(region.road_nodes.size()):
		var node = region.road_nodes[index]
		result.append(INTERCHANGE if node.is_interchange else control(arms[index], busy_at(cells, node.position_km)))
		if result[index] == SIGNALS:
			lit.append(index)
			wanted.append([arms[index], node.position_km.distance_to(region.cities[node.city_id].center_km) if node.city_id >= 0 else INF, node.position_km])
	var kept: Array[bool] = space_lights(wanted)
	for index in range(lit.size()):
		if not kept[index]:
			result[lit[index]] = unlit(arms[lit[index]])
	# The player's choices. (A side street joining a main road is no node of
	# the network: its choice only shows on the street.)
	if not region.junction_controls.is_empty():
		for index in range(region.road_nodes.size()):
			if result[index] in [NONE, INTERCHANGE]:
				continue
			var choice: Dictionary = choice_at(region, region.road_nodes[index].position_km)
			if not choice.is_empty():
				result[index] = choice.control
	return result


## Cars per hour each node lets through.
static func capacities(region) -> PackedFloat32Array:
	var controls: PackedStringArray = all(region)
	# node -> [[capacity, rank, direction, whether its traffic ends there]]: a
	# road passing through a junction on its way is not held up by it, but
	# goes first there.
	var roads: Array = []
	roads.resize(region.road_nodes.size())
	for index in range(roads.size()):
		roads[index] = []
	for link in region.road_links:
		var capacity: float = RoadGraph.link_capacity(link)
		var rank: int = RANK.get(link.road_class, 0)
		var points: PackedVector2Array = link.points
		for end in [[link.from_node_id, true], [link.to_node_id, false]]:
			var direction := Vector2.ZERO
			if points.size() >= 2:
				direction = (points[1] - points[0] if end[1] else points[-2] - points[-1]).normalized()
			roads[end[0]].append([capacity, rank, direction, true])
		for junction in link.junctions:
			var node_id: int = int(junction["node_id"])
			if node_id >= 0 and node_id < roads.size():
				var along: Vector2 = Topology.sample(points, junction["station_km"]).direction
				roads[node_id].append([capacity, rank, along, false])
				roads[node_id].append([capacity, rank, -along, false])
	var result := PackedFloat32Array()
	for index in range(roads.size()):
		var share: Array = CAPACITY_SHARE[controls[index]]
		var main: Vector2 = Vector2.ZERO
		if share[0] != share[1] and not region.junction_controls.is_empty():
			main = choice_at(region, region.road_nodes[index].position_km).get("main", Vector2.ZERO)
		var order: Array = roads[index]
		if share[0] != share[1]:
			# The main road's two approaches first.
			order.sort_custom(func(a: Array, b: Array) -> bool:
				if main != Vector2.ZERO:
					return absf(a[2].dot(main)) > absf(b[2].dot(main))
				return a[1] > b[1] if a[1] != b[1] else a[0] > b[0])
		var total := 0.0
		for place in range(order.size()):
			if order[place][3]:
				total += order[place][0] * (share[0] if place < 2 else share[1])
		result.append(total)
	return result


## The type at one node (for the inspector).
static func at(region, node_id: int) -> String:
	return all(region)[node_id]
